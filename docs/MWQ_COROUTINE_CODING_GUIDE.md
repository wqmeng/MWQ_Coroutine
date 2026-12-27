# MWQ_Coroutine Coding Guide & API Specification

> Dual-audience reference for **human Delphi/FPC engineers** and **AI coding agents**.
> Every signature, parameter, enum, constant, and thread-safety rule below reflects the real interfaces in `src/` and `adapters/`.
> For the `.coro.pas` translator CLI, IDE pre-build hooks, and diagnostic codes (`CORO000`–`CORO016`), see [MWQ_COROUTINE_COMPILER_GUIDE.md](MWQ_COROUTINE_COMPILER_GUIDE.md).

---

## 1. Quick Decision Matrix

| Goal | Use This API / Pattern | Why |
|---|---|---|
| Write readable sequential async workflows (`Await`, `try..finally`, `for`/`case`/`repeat`) | DSL template `.coro.pas` (`{ @coroutine }`) | Compiler lowers linear code into pooled state machines with LIFO cleanup unwinding. |
| Zero build-step or ultra-custom low-level state machine | Handwritten `TCoroResume` + `TCoroBlockPool` (direct runtime API) | Direct control over frame layout, wait tokens, timers, and zero-copy pointers. |
| Return one async result across threads (with error snapshot & refcount) | `TCoroFuture` | Thread-safe single-shot settlement (`fsSucceeded`/`fsFailed`/`fsCancelled`), `PeekError` without copy. |
| Post completion/cancel from worker threads safely during shutdown | `TCoroPostEndpoint` | Decouples worker lifetime from scheduler lifetime; `Detach` drops late events safely. |
| Correlate external RPC/IO requests, epochs, duplicates, late replies | `TCoroRequestTable` | Generation-checked `TCoroRequestId` + epoch validation + zero steady-state heap allocation. |
| Run async work on `MWQ.ThreadPool` (Delphi only) | `TCoroThreadPoolAdapter.Submit` / `SubmitOrdered` | Use `SubmitOrdered` whenever same-key operations must execute in strict FIFO order. |
| High-latency overlapped Windows pipes / sockets / files | `TCoroIocpEngine` (Windows only) | Single batching reaper thread + `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS` inline fast path. |
| Fast SQLite without `TDataSet`/`Variant`/FireDAC overhead | `TCoroSqliteConn` / `TCoroSqliteStmt` / `TCoroSqlitePool` | Direct `cdecl` C ABI (`sqlite3.dll` / `libsqlite3.so`), reusable prepared statements. |
| Wait for multiple futures concurrently | `TCoroWaitAll` / `TCoroWaitAny` | Non-recursive, pooled branch slots, cancels remaining subscriptions on `WaitAny` win. |
| Cascade cancellation to child coroutines | `TCoroCancelScope` | Cancels via generation-checked `TCoroHandle` only; never holds child frame pointers. |
| Deterministic unit tests / replay without sleeping | `TCoroSimulatedClock` (`tdSimulated`) | Advance virtual time via `AdvanceBy` instead of `Sleep`. |

### When Coroutines Win vs Do Not Win

- **Big wins:** high-wait / concurrent I/O (named pipes, HTTP/WebSocket/TCP RTT, slow disk/network shares, multi-stage pipelines) and **keeping GUI main threads responsive** (`MaxUiStallMs` bounded by `Poll`).
- **No speedup (overhead only):** pure CPU loops or sub-10 µs synchronous memory/cache hits where there is no wait to overlap (e.g., 256 KB cached local NTFS reads or tiny in-memory JSON blobs unless using zero-allocation streaming).

---

## 2. Core Execution Model & Hard Rules

### 2.1 Thread-Affinity Matrix

| Tag | Types / Methods | Rule |
|---|---|---|
| **Owner-thread ONLY** | `TCoroScheduler` (`Spawn`, `BeginWait`, `AttachWaitTimer`, `ScheduleTimer`, `RegisterWaitCleanup`, `TryWake`, `CancelByHandle`, `IsAlive`, `TryGetState`, `TryGetActiveToken`, `Poll`, `Reserve`, `GetStats`, `Destroy`), `TCoroBlockPool`, `TCoroTimerHeap`, `TCoroRequestTable`, `TCoroCancelScope`, `TCoroWaitAll.Start/CancelWait`, `TCoroWaitAny.Start/CancelWait` | Call exclusively from the single scheduler owner thread (e.g., main UI thread or dedicated event-loop thread). |
| **Thread-safe (Any thread)** | `TCoroScheduler.PostWake`, `TCoroScheduler.PostCancel`, `TCoroScheduler.RequestWakeup`, `TCoroInbox.Post`, `TCoroPostEndpoint` (`AddRef`, `Release`, `PostWake`, `PostCancel`, `StopAccepting`, `Detach`), `TCoroFuture` (`AddRef`, `Release`, `TrySetSucceeded`, `TrySetFailed`, `TrySetCancelled`, `Subscribe`, `Unsubscribe`, `Status`, `IsSettled`, `Payload`, `Error`, `PeekError`, `WaiterCount`), `TCoroEvent`, `TCoroIocpEngine` (`SubmitRead`, `SubmitWrite`, `CancelOp`, `WaitDrain`), `TCoroSqlitePool` (`Acquire`, `Release`, `Shutdown`) | Safe to call from worker/IO threads. User callbacks and payload release hooks are **never** invoked while holding internal locks. |

### 2.2 Non-Reentrancy Contract

- Never call `TCoroScheduler.Poll` from inside `Resume`, `Finalize`, `WaitCleanup`, `TerminalCallback`, or `WakeupCallback`.
- `WakeupCallback` must only **schedule** a future `Poll` (e.g., `PostMessage`, `TThread.Queue`, or `TEvent.SetEvent`).
- `Poll` enforces a reentrancy guard (`FInDispatch`) and increments `DispatchReentryBlocked` if violated.

### 2.3 Ownership & Lifetime Contract

1. **Handles over pointers:** Store `TCoroHandle` or `TCoroWaitToken` across async boundaries—never raw frame pointers.
2. **Every `TCoroFuture` starts with `RefCount = 1`:** Every consumer/worker that retains a future beyond the creator's scope must call `AddRef` before handoff and `Release` exactly once (in `finally` or finalizer).
3. **Every `TCoroPostEndpoint` starts with `RefCount = 1`:** Workers call `AddRef` before launching and `Release` when done. On shutdown, the owner thread calls `StopAccepting` → drains/waits → `Detach` → `Release` → frees `TCoroScheduler`.
4. **Payload ownership:** `APayload` passed to `TrySetSucceeded`, `TryWake`, `PostWake`, or `RegisterRequest` is released **exactly once** by `AReleasePayload` (`ReleasePayloadOnce`)—even if rejected, stale, duplicate, or dropped after `Detach`.
5. **Frame finalization:** Always release managed fields (`string`, dynamic arrays, interfaces) inside `AFinalize` **before** returning the block to `TCoroBlockPool.Release`.
6. **Error safety:** Never pass live `Exception` instances across threads. Copy them immediately inside `except` using `CaptureErrorSnapshot(E, code)`.
7. **Concurrency ban:** Do **not** use `TTask`. Route background work through `MWQ.ThreadPool` (`TCoroThreadPoolAdapter`) or dedicated bounded workers.

### 2.4 Cross-Compiler Rules (Delphi Win32/Win64 + FPC 3.2.2)

- Add `{$IFDEF FPC}{$mode delphi}{$H+}{$ENDIF}` at the top of shared units.
- Keep Pascal comments, XML docs, and literal messages in English; save `.pas`/`.dpr`/`.lpr` as UTF-8 with BOM + CRLF.
- Prefer plain callbacks (`TCoroResume`, `TCoroFinalize`, `TCoroPoolWorkProc`, `TCoroWakeupProc`) over anonymous methods/closures.
- Do not use `for..in` over Spring collections (`IList`/`IDictionary`); snapshot via `ToArray` and iterate by index.
- Do not modify `src/` or external repos unless explicitly asked; optional adapters live in `adapters/`.

---

## 3. Complete Public API Reference

### 3.1 `MWQ.Coroutine.Types`

Core value types, callbacks, and sentinel constants.

| Symbol | Kind / Values | Purpose |
|---|---|---|
| `TCoroHandle` | `record { Index, Generation: Cardinal }` | Slot + reuse generation in one scheduler. `Generation = 0` is invalid. |
| `TCoroWaitToken` | `record { Handle: TCoroHandle; WaitSequence: UInt64 }` | Distinguishes successive waits on the same frame so stale wakes are ignored. |
| `TCoroStep` | `(crYielded, crSuspended, crCompleted, crFailed, crCancelled)` | Return value of one `TCoroResume` step. |
| `TCoroFrameState` | `(csReady, csRunning, csWaiting, csCompleted, csFailed, csCancelled)` | Internal frame lifecycle state. |
| `TCoroFutureStatus` | `(fsPending, fsSucceeded, fsFailed, fsCancelled)` | Outcome of an async operation in `TCoroFuture`. |
| `TCoroWaitResult` | `(wrCompleted, wrTimeout, wrCancelled)` | What ended the wait (independent of operation outcome). |
| `TCoroTimeDomain` | `(tdRealTime, tdSimulated)` | Clock domain for timers. |
| `TCoroTimerId` | `UInt64` | Generation-checked timer handle in one `TCoroTimerHeap`. |
| `TCoroErrorSnapshot` / `PCoroErrorSnapshot` | `record { Code: Integer; ErrorType, Message, StackTrace: string }` | Detached immutable error snapshot safe across threads. |
| `TCoroContext` / `PCoroContext` | `record { Handle, WaitSequence, CancelRequested, UserData, WaitResult, WakePayload }` | Borrowed **only during a single `Resume` call**; never cache the pointer. |
| `TCoroResume` | `function(AFrame: Pointer; ACtx: PCoroContext): TCoroStep` | Executes one non-blocking step of a coroutine. |
| `TCoroFinalize` | `procedure(AFrame: Pointer)` | Single-shot frame cleanup callback. |
| `TCoroPayloadRelease` | `procedure(APayload: Pointer)` | Single-shot opaque payload destructor. |
| `TCoroWakeupProc` | `procedure(AUserData: Pointer)` | Plain non-reentrant host wake hook. |
| `TCoroWakeupCallback` | `procedure of object` | Method form of host wake hook. |
| `CORO_INVALID_HANDLE` | `(Index: 0; Generation: 0)` | Sentinel invalid handle. |
| `CORO_INVALID_TOKEN` | `(Handle: invalid; WaitSequence: 0)` | Sentinel invalid wait token. |
| `CORO_INVALID_TIMER_ID` | `0` | Sentinel invalid timer id. |

---

### 3.2 `MWQ.Coroutine.Core`

Pure helper functions (stateless, safe on any thread).

| Signature | Semantics |
|---|---|
| `function IsHandleValid(const AHandle: TCoroHandle): Boolean;` | Returns `True` when `AHandle.Generation <> 0`. |
| `function HandlesEqual(const ALeft, ARight: TCoroHandle): Boolean;` | Returns `True` when both are valid and match `(Index, Generation)`. |
| `function MakeWaitToken(const AHandle: TCoroHandle; AWaitSequence: UInt64): TCoroWaitToken;` | Packs handle + wait sequence into a token. |
| `function IsCurrentWait(const ACurrent, AIncoming: TCoroWaitToken; AWaiting: Boolean): Boolean;` | Guards wake delivery: returns `True` only when waiting, nonzero generation, and exact match. |
| `function CaptureErrorSnapshot(AException: Exception; ACode: Integer = 0; const AStackTrace: string = ''): TCoroErrorSnapshot;` | Copies `ClassName` and `Message` inside `except`. |
| `function MakeErrorSnapshot(ACode: Integer; const AErrorType, AMessage: string): TCoroErrorSnapshot;` | Builds an error snapshot without an `Exception` object. |
| `procedure ClearErrorSnapshot(var ASnapshot: TCoroErrorSnapshot);` | Resets all snapshot fields. |
| `function IsTerminalFrameState(AState: TCoroFrameState): Boolean;` | `True` for `csCompleted`, `csFailed`, `csCancelled`. |
| `procedure FinalizeFrameOnce(var AFrame: Pointer; var AFinalize: TCoroFinalize);` | Clears both pointers before invoking `AFinalize` (prevents double-free/reentrancy). |
| `procedure ReleasePayloadOnce(var APayload: Pointer; var ARelease: TCoroPayloadRelease);` | Clears both pointers before invoking `ARelease`. |

---

### 3.3 `MWQ.Coroutine.Pool` (`TCoroBlockPool`)

Owner-thread slab allocator for fixed-size frames/buffers. Returned addresses stay stable even when new slabs are appended.

| Member | Signature | Notes |
|---|---|---|
| `Create` | `constructor Create(ABlockSize: NativeUInt; AInitialBlocks: Integer; AGrowable: Boolean = True; AGrowthBlocks: Integer = 0);` | Aligns block size up to pointer size; pre-allocates first slab. |
| `Acquire` | `function Acquire: Pointer;` | O(1) pop from free-list; returns `nil` if exhausted and `AGrowable = False`. Memory is **not zeroed** automatically—call `FillChar` if needed. |
| `Release` | `procedure Release(ABlock: Pointer);` | O(1) return to free-list; ignores `nil`. Finalize managed fields first. |
| `Reserve` | `procedure Reserve(AMinBlocks: Integer);` | Pre-allocates one slab if current capacity < `AMinBlocks`. |
| Properties | `BlockSize`, `Capacity`, `InUseCount`, `FreeCount`, `PeakInUseCount`, `SlabCount` | Diagnostic counters for leak and high-water verification. |

---

### 3.4 `MWQ.Coroutine.Clock` & `MWQ.Coroutine.Timer`

- **`TCoroMonotonicClock`**: real-time monotonic clock (`tdRealTime`, backed by `GetTickCount64`).
- **`TCoroSimulatedClock(AInitialMs: Int64 = 0)`**: deterministic clock (`tdSimulated`) with `SetTimeMs(ATimeMs)` and `AdvanceBy(ADeltaMs)` (rejects negative deltas).
- **`TCoroTimerHeap`**: owner-thread indexed min-heap ordered by `(DeadlineMs, Order)`:
  - `Schedule(ADeadlineMs, AToken, AUserData = nil): TCoroTimerId`
  - `Cancel(ATimerId): Boolean`
  - `PeekNextDeadline(out ADeadlineMs): Boolean`
  - `PopDue(ANowMs, out AEntry): Boolean`
  - `Clear`, `Reserve(AMinCapacity)`, `Domain`, `Count`, `SlotCapacity`.

---

### 3.5 `MWQ.Coroutine.Inbox` & `MWQ.Coroutine.Event` & `MWQ.Coroutine.Stats`

- **`TCoroInbox`**: short-lock MPSC ring buffer (`iekWake`, `iekCancel`, `iekCustom`).
  - `Post(const AEvent): Boolean` (thread-safe; releases payload outside lock if closed)
  - `TryPop(out AEvent): Boolean`, `HasPending`, `Close`, `Reserve(AMinCapacity)`, `Count`, `IsClosed`
  - `ReleaseInboxEventPayload(var AEvent)` (single-shot payload cleanup)
- **`TCoroEvent`**: reusable generation-checked waiter list (callbacks always run outside lock).
  - `Subscribe(AScheduler, AToken, ACallback = nil, AUserData = nil): TCoroSubId` (returns `CORO_INVALID_SUB_ID` if already signaled)
  - `Unsubscribe(ASubId): Boolean` (O(1))
  - `Signal(AKeepSignaled: Boolean = True): Integer` (returns count notified)
  - `Reset`, `Reserve(AMinCapacity)`, `WaiterCount`, `IsSignaled`
- **`TCoroStatsSnapshot`**: stack-filled record (`ClearStatsSnapshot(out AStats)`).

---

### 3.6 `MWQ.Coroutine.Scheduler` (`TCoroScheduler`)

Single-threaded, non-reentrant scheduler managing frame slots, ready ring, cross-thread inbox, and dual-domain timers.

| Method | Signature | Thread Safety | Semantics / Use Case |
|---|---|---|---|
| `Create` | `constructor Create(ARealClock: TCoroClock = nil; ASimClock: TCoroClock = nil; AOwnsClocks: Boolean = False);` | Owner | Creates default monotonic clock if `ARealClock = nil`. Supply `TCoroSimulatedClock` for tests. |
| `SetWakeupCallback` | `procedure SetWakeupCallback(ACallback: TCoroWakeupProc; AUserData: Pointer = nil);` | Setup | Called outside locks when inbox/ready transitions from empty; must **not** call `Poll`. |
| `SetTerminalCallback` | `procedure SetTerminalCallback(ACallback: TCoroTerminalProc; AUserData: Pointer = nil);` | Setup | Fires once after a frame finishes and is finalized. |
| `Reserve` | `procedure Reserve(ASlotCapacity: Integer; AReadyCapacity: Integer = 0; AInboxCapacity: Integer = 0; ATimerCapacity: Integer = 0);` | Owner | Pre-allocates rings/heaps before hot loop to eliminate runtime resizing. |
| `Spawn` | `function Spawn(AFrame: Pointer; AResume: TCoroResume; AFinalize: TCoroFinalize; AUserData: Pointer = nil): TCoroHandle;` | Owner | Registers frame and queues first step for next `Poll`. |
| `BeginWait` | `function BeginWait(const AHandle: TCoroHandle; out AToken: TCoroWaitToken): Boolean;` | Owner | Transitions running frame to `csWaiting` and assigns unique `WaitSequence`. |
| `AttachWaitTimer` | `function AttachWaitTimer(const AToken: TCoroWaitToken; ADeadlineMs: Int64; ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;` | Owner | Attaches timeout to active wait; auto-cancelled when wait wakes/cancels. |
| `ScheduleTimer` | `function ScheduleTimer(ADeadlineMs: Int64; const AToken: TCoroWaitToken; ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;` | Owner | Schedules an independent timer event carrying `AToken`. |
| `RegisterWaitCleanup` | `function RegisterWaitCleanup(const AToken: TCoroWaitToken; ACleanup: TCoroWaitCleanupProc; AData: Pointer): Boolean;` | Owner | Fires cleanup on owner thread when wait ends by wake, timeout, cancel, or exception. |
| `TryWake` | `function TryWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult; APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | Owner | Synchronous owner-thread wake; stale token returns `False` and releases payload once. |
| `CancelByHandle` | `function CancelByHandle(const AHandle: TCoroHandle): Boolean;` | Owner | Validates generation; cancels active wait or flags `CancelRequested = True`. |
| `PostWake` | `function PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult; APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | **Any** | Posts wake event to inbox and signals `WakeupCallback`. |
| `PostCancel` | `function PostCancel(const AHandle: TCoroHandle): Boolean;` | **Any** | Posts cancel request to inbox and signals `WakeupCallback`. |
| `IsAlive` / `TryGetState` / `TryGetActiveToken` | Query helpers | Owner | Safe inspection using generation-checked handles. |
| `RequestWakeup` | `procedure RequestWakeup;` | **Any** | Triggers host wakeup without inline `Poll`. |
| `Poll` | `function Poll(AMaxSteps: Integer = 64; AMaxBudgetMs: Integer = 0): Integer;` | Owner | Drains inbox, fires due timers, executes bounded steps. Returns `0` (more work due now), `>0` (ms until next real-time timer), or `-1` (idle). |
| `GetStats` | `procedure GetStats(out AStats: TCoroStatsSnapshot);` | Owner | Stack-only snapshot (zero allocation). |
| Properties | `Inbox`, `ActiveCount`, `ReadyCount`, `InboxPendingCount`, `RealTimerCount`, `SimTimerCount`, `WakePending`, `DispatchReentryBlocked`, `InboxProcessedCount`, `TimerFiredCount`, `StepsExecutedCount`, `WakeupSignalsCount` | Owner (read) | Live diagnostics and wait-loop termination conditions. |

---

### 3.7 `MWQ.Coroutine.Future` (`TCoroFuture`, `TCoroWaitAll`, `TCoroWaitAny`)

#### `TCoroFuture` (thread-safe, ref-counted, starts at `RefCount = 1`)

| Member | Signature | Semantics |
|---|---|---|
| `Create` | `constructor Create(AInitialWaiters: Integer = 8);` | Creates pending future with `RefCount = 1`. |
| `AddRef` / `Release` | `function AddRef/Release: Integer;` | Atomic refcount; destroys and releases stored payload at `0`. |
| `TrySetSucceeded` | `function TrySetSucceeded(APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | First settle wins. Rejected payload is released once. |
| `TrySetFailed` | `function TrySetFailed(const AError: TCoroErrorSnapshot): Boolean;` | Settles with detached error snapshot. |
| `TrySetCancelled` | `function TrySetCancelled: Boolean;` | Settles as `fsCancelled`. |
| `Subscribe` | `function Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken; ACallback: TCoroNotifyProc = nil; AUserData: Pointer = nil): TCoroSubId;` | Parks waiter or notifies immediately (returning `CORO_INVALID_SUB_ID`). |
| `Unsubscribe` | `function Unsubscribe(ASubId: TCoroSubId): Boolean;` | O(1) unsubscribe (always call in cleanup/cancel path). |
| `PeekError` | `function PeekError: PCoroErrorSnapshot;` | Zero-copy read-only pointer once settled (`nil` while pending). |
| Properties | `Status`, `IsSettled`, `Payload`, `Error`, `WaiterCount` | Outcome and waiter inspection. |

#### `TCoroWaitAll` / `TCoroWaitAny` (owner-thread coordinators)

- `Reserve(AMinCapacity)` — pre-allocate branch slots.
- `Start(AScheduler, AToken, AFutures, out AImmediate): Boolean`
  - `TCoroWaitAll`: `AImmediate = True` if all futures already settled (empty array completes immediately with `True`). Call `GetStatuses(var AStatuses: TCoroStatusArray)` after wake.
  - `TCoroWaitAny`: `AImmediate = True` if any future already settled (empty array returns `False`). Inspect `HasWinner`, `WinnerIndex`, `WinnerStatus`. Remaining subscriptions are auto-unsubscribed when the first branch wins.
- `CancelWait` — unsubscribes remaining branches without cancelling shared futures.

---

### 3.8 `MWQ.Coroutine.Request` (`TCoroPostEndpoint`, `TCoroRequestTable`)

- **`TCoroPostEndpoint`** (thread-safe, ref-counted, starts at `RefCount = 1`):
  - `Create(AScheduler)`, `AddRef`, `Release`, `StopAccepting`, `Detach`, `PostWake`, `PostCancel`, `IsActive`, `IsAccepting`.
  - **Shutdown order:** `StopAccepting` → wait/cancel workers → `Detach` → owner `Release` → `Scheduler.Free`.
- **`TCoroRequestTable`** (owner-thread, generation-checked `TCoroRequestId`):
  - `Reserve(AMinCapacity)`, `AdvanceEpoch: Cardinal` (invalidates responses from prior sessions/connections)
  - `RegisterRequest(AToken, AFuture, AContextPtr = nil, AReleaseContext = nil): TCoroRequestId`
  - `RejectRequest(ARequestId, AError): Boolean`
  - `CompleteRequest(ARequestId, AEpoch, AStatus, APayload = nil, AReleasePayload = nil): Boolean`
  - `FailRequest(ARequestId, AEpoch, AError): Boolean`
  - `CancelRequest(ARequestId): Boolean`
  - `RecordLateCompletion`, `FinalizeUnstarted: Integer`, `FillStats(var AStats)`
  - Properties: `CurrentEpoch`, `InFlightCount`, `RejectedCount`, `CancelledCount`, `LateCompletionCount`, `DuplicateCompletionCount`.

---

### 3.9 `MWQ.Coroutine.Cancel` (`TCoroCancelScope`)

Owner-thread child handle tracker (never stores frame pointers):
- `Create(AInitialCapacity = 8)`, `Reserve(AMinCapacity)`
- `AddChild(AScheduler, AChild)` (if scope already cancelled, immediately calls `CancelByHandle(AChild)`)
- `CancelAll(AScheduler): Integer` (returns count of live children accepting cancellation)
- `Reset`, `IsCancelled`, `ChildCount`.

---

### 3.10 Optional Adapters (`adapters/`)

#### `MWQ.Coroutine.ThreadPool` (Delphi only; does not modify `MWQ.ThreadPool`)

- `TCoroPoolWorkProc = procedure(AWorkCtx: Pointer; out APayload: Pointer; out ARelease: TCoroPayloadRelease);`
- `TCoroThreadPoolAdapter`:
  - `Create(APool: TCommonThreadPool; AKind: Integer; AOwnerId: UIntPtr = 0)`
  - `RegisterKind(AName, AMaxWorkers, ARateCapacity = 0, ARateRefillPerSec = 0, ADefaultPriority = 0)`
  - `Submit(AEndpoint, AFuture, AToken, AKey, AWork, AWorkCtx = nil, AReleaseWorkCtx = nil, ACanRetry = False): IThreadTask` — concurrent execution across workers; `CanRetry` defaults to `False` so coroutine timers own retry backoff.
  - `SubmitOrdered(...)` — **strict per-key FIFO** via `TCoroOrderedGate` (at most 1 in-flight task per `AKey`; distinct keys still run in parallel!).
  - `CancelQueuedOrdered: Integer` — cancels queued ordered tasks not yet handed to the pool.
- Note: Do **not** hold a scheduler lock while calling `Submit`/`SubmitOrdered`; caller owns `APool` lifetime.

#### `MWQ.Coroutine.SqliteNative` (Cross-platform: Windows `sqlite3.dll`, POSIX/Android `libsqlite3.so`, macOS `libsqlite3.dylib`)

- `TCoroSqliteConn`: `Open(ADbPath, ALibraryPath = '', ABusyTimeoutMs = 5000, ASingleThreadOwned = True)` (`SQLITE_OPEN_NOMUTEX` when single-thread owned), `Close`, `Exec(ASql)`, `Prepare(ASql): TCoroSqliteStmt`, `BeginTransaction`, `Commit`, `Rollback`, `Changes`, `LastError`, `IsOpen`, `Handle`.
- `TCoroSqliteStmt`: `Reset`, `ClearBindings`, `BindInt64`/`BindDouble`/`BindText`/`BindNull` (**1-based** parameter index), `StepRaw`, `ExecStep`, `StepRow`, `ColumnIsNull`/`ColumnInt64`/`ColumnDouble`/`ColumnText` (**0-based** column index), `Handle`.
- `TCoroSqlitePool`: `Create(ADbPath, ALibraryPath = '', AMaxSize = 1, ABusyTimeoutMs = 5000)`, `Acquire`, `Release(var AConn)`, `Shutdown`, `MaxSize`. (Default `MaxSize = 1` matches SQLite WAL single-writer best practice.)

#### `MWQ.Coroutine.IOCP` (Windows only)

- `TCoroIocpEngine`:
  - `Create(AInitialOps: Integer = 128)` — starts one batching reaper thread (`GetQueuedCompletionStatusEx`).
  - `AssociateHandle(AHandle: THandle): Boolean` — binds overlapped handle and activates `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS` when supported (tracked per-handle with a 4096-entry cap to avoid double completion and unbounded growth).
  - `SubmitRead` / `SubmitWrite(AHandle, ABuffer, ALength, AOffset, AEndpoint, AToken, AFuture, ADoneEvent = nil, ATag = 0): PCoroIocpOp` — inline completes when `ReadFile`/`WriteFile` succeeds synchronously and skip mode is active; otherwise completes via reaper thread.
  - `CancelOp(AOp): Boolean` (`CancelIoEx`), `ReleaseOp(var AOp)` (call only after `AOp^.Completed = 1`), `WaitDrain(ATimeoutMs = 5000): Boolean`, `Shutdown`.
  - **Shutdown order:** `WaitDrain` → `Shutdown` → `ReleaseOp` for every op → free buffers → `CloseHandle`.

---

## 4. End-to-End Coding Recipes

### Recipe 1: Linear `.coro.pas` DSL Workflow (Recommended)

Author in `Order.Workflow.coro.pas` (let IDE Pre-Build expand into `coro_gen/Order.Workflow.pas`):

```pascal
unit Order.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Order.AsyncOps;

type
  TOrderInput = record
    Scheduler: TCoroScheduler;   // Required so compiler resolves scheduler
    Ctx: POrderCtx;
    RetryLimit: Integer;
  end;

{ @coroutine }
procedure OrderSubmitWorkflow(const AInput: TOrderInput);

implementation

{ @coroutine }
procedure OrderSubmitWorkflow(const AInput: TOrderInput);
var
  LFut: TCoroFuture;
  LAttempt: Integer;
begin
  LFut := nil;
  try
    for LAttempt := 1 to AInput.RetryLimit do
    begin
      LFut := SubmitOrderRequest(AInput.Ctx, LAttempt);
      Await(LFut);
      if LFut.Status = fsSucceeded then
      begin
        MarkOrderSucceeded(AInput.Ctx);
        Exit;                   // Unwinds try..finally in LIFO order
      end;
      ReleaseOrderFuture(LFut);
    end;
    MarkOrderFailed(AInput.Ctx, 'All retry attempts failed');
  finally
    ReleaseOrderFuture(LFut);   // Synchronous cleanup only (no Await here)
    FinishOrderTask(AInput.Ctx);
  end;
end;

end.
```

Call from normal Pascal code (`uses Order.Workflow;`):

```pascal
LHandle := SpawnOrderSubmitWorkflow(LInput);
```

### Recipe 2: Handwritten State Machine (Direct Runtime API, with Timeout & Cleanup)

```pascal
type
  PMyFrame = ^TMyFrame;
  TMyFrame = record
    State: Integer;
    Scheduler: TCoroScheduler;
    Future: TCoroFuture;
    SubId: TCoroSubId;
    Token: TCoroWaitToken;
    Done: Boolean;
  end;

procedure ClearMyWait(AData: Pointer);
var
  LFrame: PMyFrame;
begin
  LFrame := PMyFrame(AData);
  if (LFrame^.Future <> nil) and (LFrame^.SubId <> CORO_INVALID_SUB_ID) then
  begin
    LFrame^.Future.Unsubscribe(LFrame^.SubId);
    LFrame^.SubId := CORO_INVALID_SUB_ID;
  end;
end;

function MyResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PMyFrame;
begin
  LFrame := PMyFrame(AFrame);
  case LFrame^.State of
    0:
      begin
        if not LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token) then
          Exit(crFailed);
        LFrame^.State := 1;
        LFrame^.Scheduler.RegisterWaitCleanup(LFrame^.Token, ClearMyWait, LFrame);
        // Optional timeout:
        LFrame^.Scheduler.AttachWaitTimer(LFrame^.Token,
          GetNowMs + 5000, tdRealTime);
        LFrame^.SubId := LFrame^.Future.Subscribe(LFrame^.Scheduler, LFrame^.Token);
        if LFrame^.SubId = CORO_INVALID_SUB_ID then
        begin
          // Already settled: scheduler receives immediate wake; stay suspended for this step.
        end;
        Result := crSuspended;
      end;
    1:
      begin
        ClearMyWait(LFrame);
        if ACtx^.CancelRequested then
          Exit(crCancelled);
        if ACtx^.WaitResult = wrTimeout then
          Exit(crFailed);
        LFrame^.Done := LFrame^.Future.Status = fsSucceeded;
        Result := crCompleted;
      end;
  else
    Result := crFailed;
  end;
end;

procedure MyFinalize(AFrame: Pointer);
var
  LFrame: PMyFrame;
begin
  LFrame := PMyFrame(AFrame);
  ClearMyWait(LFrame);
  if LFrame^.Future <> nil then
  begin
    LFrame^.Future.Release;
    LFrame^.Future := nil;
  end;
  GFramePool.Release(LFrame);
end;
```

### Recipe 3: Cross-Thread Worker Completion (`TCoroPostEndpoint` + `TCoroFuture`)

```pascal
// On owner thread before spawning worker:
LEndpoint.AddRef;
LFuture.AddRef;
StartWorker(LEndpoint, LFuture, LToken);

// Inside worker thread:
try
  // ... blocking work ...
  LFuture.TrySetSucceeded(LResultPtr, @ReleaseResult);
  LEndpoint.PostWake(LToken, wrCompleted);
except
  on E: Exception do
  begin
    LFuture.TrySetFailed(CaptureErrorSnapshot(E, 500));
    LEndpoint.PostWake(LToken, wrCompleted);
  end;
end;
LFuture.Release;
LEndpoint.Release;

// During owner shutdown (strict order):
LEndpoint.StopAccepting;
WaitForWorkersToExit;
LEndpoint.Detach;
LEndpoint.Release;
LScheduler.Free;
```

### Recipe 4: Fan-Out / Fan-In (`TCoroWaitAll` & `TCoroWaitAny`)

```pascal
// Inside owner-thread Resume step:
LWaitAll := TCoroWaitAll.Create(Length(LFutures));
if LWaitAll.Start(LScheduler, LToken, LFutures, LImmediate) then
begin
  if LImmediate then
  begin
    LWaitAll.GetStatuses(LStatuses);
    // Process immediately without suspending.
  end
  else
    Exit(crSuspended);
end;
// On WaitAny win: inspect LWaitAny.HasWinner, LWaitAny.WinnerIndex, LWaitAny.WinnerStatus.
// Always free/CancelWait in frame finalize or cleanup.
```

### Recipe 5: Strict Per-Key FIFO (`TCoroThreadPoolAdapter.SubmitOrdered`)

```pascal
LAdapter := TCoroThreadPoolAdapter.Create(LPool, KIND_DB_WRITE);
LAdapter.RegisterKind('CoroDbWrite', 4);
// Same AKey (e.g. account/symbol id) executes strictly FIFO; different keys run in parallel:
LAdapter.SubmitOrdered(LEndpoint, LFut1, LTok1, LSymbolKey, @DoWriteWork, LCtx1, @FreeCtx);
LAdapter.SubmitOrdered(LEndpoint, LFut2, LTok2, LSymbolKey, @DoWriteWork, LCtx2, @FreeCtx);
// Shutdown before freeing LPool:
LAdapter.CancelQueuedOrdered;
LAdapter.Free;
```

### Recipe 6: Deterministic Testing with `TCoroSimulatedClock`

```pascal
LClock := TCoroSimulatedClock.Create(0);
LSched := TCoroScheduler.Create(nil, LClock, True);
try
  // Attach timer with tdSimulated, Poll, then jump virtual time with zero Sleep:
  LSched.Poll(64, 0);
  LClock.AdvanceBy(5000);
  LSched.Poll(64, 0);
finally
  LSched.Free;
end;
```

### Recipe 7: Safe Host Event-Loop Integration (VCL / FMX / LCL)

```pascal
procedure OnWakeup(AUserData: Pointer);
begin
  // Non-reentrant: ONLY notify host loop; never call Poll here!
  PostMessage(HWND(AUserData), WM_CORO_WAKE, 0, 0);
end;

// In WM_CORO_WAKE handler or idle loop on owner thread:
LSched.Poll(64, 8); // Bounded step count + 8 ms UI budget
```

### Recipe 8: Windows IOCP Overlapped I/O (`TCoroIocpEngine`)

```pascal
LIocp := TCoroIocpEngine.Create(64);
try
  if not LIocp.AssociateHandle(LPipeOrFileHandle) then
    raise Exception.Create('AssociateHandle failed');
  LOp := LIocp.SubmitRead(LPipeOrFileHandle, LBuf, 64, 0,
    LEndpoint, LToken, LFuture, nil, 0);
  // Wait for coroutine resume or future settle...
  LIocp.WaitDrain(3000);
finally
  LIocp.Shutdown;
  LIocp.ReleaseOp(LOp);
  LIocp.Free;
  CloseHandle(LPipeOrFileHandle);
end;
```

### Recipe 9: Native SQLite3 Prepared Statement Reuse

```pascal
LConn := TCoroSqliteConn.Create;
LStmt := nil;
try
  LConn.Open(LDbPath, 'sqlite3.dll', 5000, True);
  LConn.Exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;');
  LStmt := LConn.Prepare('INSERT OR REPLACE INTO kv(id, val) VALUES(?, ?);');
  LConn.BeginTransaction;
  try
    for I := 1 to 100 do
    begin
      LStmt.Reset;
      LStmt.ClearBindings;
      LStmt.BindInt64(1, I);          // 1-based
      LStmt.BindText(2, 'val');       // 1-based
      LStmt.ExecStep;
    end;
    LConn.Commit;
  except
    LConn.Rollback;
    raise;
  end;
finally
  LStmt.Free;
  LConn.Free;
end;
```

---

## 5. Anti-Patterns & Common Pitfalls

| ❌ Wrong | ✅ Right |
|---|---|
| Calling `LSched.Poll` inside `WakeupCallback` or `Resume` | Only signal host loop (`PostMessage`/`TEvent.SetEvent`) and poll on owner thread outside dispatch. |
| Returning `APayload` without `AddRef` on `TCoroFuture` / `TCoroPostEndpoint` | `AddRef` before handing to a worker; `Release` exactly once on worker exit. |
| Storing `PCoroContext` or raw child frame pointers across `Await` | Copy values into the frame record; store `TCoroHandle` / `TCoroWaitToken` only. |
| Using `TTask.Run` for coroutine background work | Use `TCoroThreadPoolAdapter` (`MWQ.ThreadPool`) or bounded worker threads. |
| Using `Submit` when two operations on the same key must stay ordered | Use `SubmitOrdered` (`TCoroOrderedGate`). |
| Passing a live `Exception` object across threads | Call `CaptureErrorSnapshot(E, code)` inside `except` and pass `TCoroErrorSnapshot`. |
| Closing/freeing IOCP buffers before `WaitDrain` + `Shutdown` | Always drain and shut down `TCoroIocpEngine` before `ReleaseOp`, buffer free, and `CloseHandle`. |
| Using `Await` inside `try..finally` cleanup or `try..except` spanning `Await` (`.coro.pas`) | Keep `finally` synchronous (`CORO004`); inspect `LFut.Status`/`PeekError` after `Await` (`CORO006`). |
| Multiple apps scanning and writing the same shared `..\gen\` folder | Owner package expands its `.coro.pas` into its own `coro_gen/`; consumers only `uses` that `coro_gen/`. |
| Forgetting to reset `TCoroSqliteStmt` or passing 0-based `Bind*` index | `Bind*` is **1-based**, `Column*` is **0-based**; call `Reset` + `ClearBindings` between iterations. |

---

## 6. AI Agent Checklist (Verify Before Finishing)

- [ ] No `TTask` usage anywhere; background work uses `MWQ.ThreadPool` or bounded workers.
- [ ] All owner-thread APIs (`TCoroScheduler.Poll/Spawn/CancelByHandle`, `TCoroBlockPool`, `TCoroRequestTable`, `TCoroCancelScope`) are called only from the scheduler owner thread.
- [ ] Every cross-thread handoff pairs `AddRef` with single-shot `Release` on both `TCoroFuture` and `TCoroPostEndpoint`.
- [ ] Every `APayload` has a single-shot `AReleasePayload` or explicit owner cleanup on all paths (success, failure, timeout, cancel, shutdown).
- [ ] `WakeupCallback` never reenters `Poll`.
- [ ] Shutdown order follows: `StopAccepting` → drain/wait workers (`WaitDrain`) → `Detach` → `Release` → `Scheduler.Free` → free pools/handles.
- [ ] `.coro.pas` files follow compiler rules (`{ @coroutine }`, `TCoroScheduler` resolvable, no `with`/`for..in`/nested procs, no `Await` in `finally`/`except`, unique `unit` names across packages).
- [ ] Code uses `{$IFDEF FPC}{$mode delphi}{$H+}{$ENDIF}` for shared units, English comments/strings, and UTF-8 BOM + CRLF encoding.
- [ ] No `for..in` enumeration over Spring collections.
- [ ] Verified warning-free on target compilers (DCC32/DCC64 and/or FPC `-gh` with `0` unfreed blocks).
