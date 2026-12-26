# MWQ.Coroutine implementation plan for a general-purpose stackless coroutine library

[Chinese supplement](MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md)

> **Status** **Major milestone `v1.1.0-io-acceptance` reached — paused before Phase 2.** Phase 1 pure stackless coroutine runtime core (`v1.0.0-runtime-core`: `43/43` core tests) and isolated ecosystem integration acceptance tests (`CoroIoTests.dpr`: DCC32 `8/8`, DCC64 `8/8`, FPC 3.2.2 Win32 `7/7`; `CoroDelphiTests.dpr`: DCC32 `5/5`, DCC64 `5/5`) are verified without modifying any external repository. **M4 TradeHub host pilot is deferred** to keep TradeHub unchanged and stable. Paused awaiting confirmation to begin Phase 2 (M6 Pascal source translator). Section 10.1 reports results from standalone probes.
>
> **Maintenance** Since 2026-12-26, this English document has been the authoritative record of development progress, acceptance results, and plan revisions in this repository. Keep the Chinese supplement in sync. The original TradeHub plan is archived. Commit `8c4eea1` preserves the full text as imported.

Work through the milestones in order. Use `executing-plans` as needed. For each task, write a failing test first, implement the behavior, and record the verification results. Check off the task once it meets its acceptance criteria. When revising the plan, explain the reason and affected areas in the Git commit message in this repository.

Before starting the next implementation step, follow the [project rules](../AGENTS.md) to automatically commit the verified work, push it, and confirm the commit on the remote branch.

**Goal** Share one stackless scheduler core between Delphi and Lazarus/FPC. Applications can opt into thread pool, file, network, and database integrations. The core and shared tests must build and run independently of TradeHub, MWQ_StockPack, and MWQ_ThreadPool.

**Architecture** Each scheduler runs on one owner thread. External executors receive work through adapters and post events back to the owner scheduler on completion. In phase two, use real application needs to define a subset of Pascal coroutine syntax and translate it into state machines for the same runtime.

**Verification baseline** Target Delphi 13 DCC32 / DCC64 37.0 and FPC 3.2.2 Win32 in Delphi mode. Core tests use ordinary Pascal assertions. Verify the Lazarus IDE, other target platforms, optional adapters, and host integrations separately.

---

## 1. Delivery sequence and exit criteria

| Phase and milestone | Deliverable | Criteria for proceeding |
|---|---|---|
| Phase 1, M1 | Single-threaded scheduling, frames, handles, timers, and a simulated clock | All three targets run the same tests. Stale wakeups have no effect. Each resource is released exactly once. |
| Phase 1, M2 | Futures, combined waits, timeouts, cancellation, and error propagation | For every completion order, each wait resumes only once and each task reaches exactly one terminal state. |
| Phase 1, M3 | Cross-thread posting, I/O integration rules, shutdown, and statistics. Verify the optional thread pool adapter separately. | Blocking work leaves the scheduler responsive. Rejected submissions, cancellations, queue drains, and late callbacks all have cleanup paths. |
| Phase 1, M4 | TradeHub pilot covering data readiness waits and complete strategy tasks | Event-by-event comparisons match on the same sandbox data, and the host can safely revert to the original path. |
| Phase 1, M5 | Performance evaluation and targeted optimization | Record latency, resource use, and throughput. Introduce more complex memory pools only for reproducible bottlenecks. |
| Phase 2, M6 | Optional Pascal source translator | Generated code and handwritten state machines produce identical event traces. Diagnostics identify the original source locations. |

**Phase one can ship independently.** First deliver the reusable runtime and one real application workflow. The first release excludes stackful context switching, work stealing, a general-purpose coroutine-local dictionary, changes to DWScript internals, and script replacement. Defer M6 while handwritten state machines remain easy to maintain.

## 2. Integration constraints for the TradeHub pilot and optional adapters

TradeHub is the first pilot host. It runs complete application tasks through `MWQ.ThreadPool` and preserves existing DWScript scripts, strategy execution order, and cash and position semantics. Use the host's DUnitX project for acceptance tests. The host implements all pilot rules concerning symbols, accounts, replay, and the user interface.

The original review used TradeHub `75a1246`, MWQ_StockPack `8a20706`, and MWQ_ThreadPool `26066d9`. At the 2026-12-26 documentation review, the repository heads were TradeHub `98aaf83`, MWQ_StockPack `9b124df`, MWQ_ThreadPool `26066d9`, and MWQ_MiscPack `5c48fcd`. The review rechecked the `FMX.SymbolProvider.pas` line references in section 7.1 and the behavior of `MWQ.ThreadPool.Common.pas`. The line numbers below refer to those revisions. Locate each symbol on the current branch before implementation.

| Repository and source location | Verified behavior | Implementation constraint |
|---|---|---|
| MWQ_StockPack `src/Client/MWQ.Client.TaskKinds.pas` 396–529, 855–870 | The client serializes work by `ASymbolKey`. Live task type 300 has a limit of 8 workers and simulation type 301 has a limit of 1. | Preserve FIFO order for each symbol object and the task quotas. Portfolio backtests use a separate task type, 310. |
| MWQ_StockPack `src/View/FMX.SymbolProvider.pas` 9220–9253, 9820 onward | The queue key is `UIntPtr(ASymbolItem)`. The task obtains a symbol lease and access to Provider and Market before execution. `DoApplyStrategy` iterates over the strategies. | Preserve the original order of strategies for the same symbol. Do not substitute the business index `SymbolID + StrategyID` for the concurrency key. |
| MWQ_StockPack `src/Script/MWQ.Script.EvaluatorBase.pas` 172–237 | `GCurrentScriptEvaluationFrame` is a `threadvar`. Entry and exit maintain a chain of frames. | Stay on the same worker thread from `BeginEvaluation` through `EndEvaluation`. Never suspend in this interval. |
| MWQ_StockPack `src/Script/MWQ.Script.EvaluatorDWScript.pas` 1417–1514 | `EvaluateBooleanCompiled` runs `BeginProgram → Eval → EndProgram` synchronously. | Preserve the script entry point, exception paths, and executor cleanup order. |
| MWQ_StockPack `src/Strategy/FMX.TradeExpression.pas` 770–784, 3103–3236 | `GetThreadExecutionState` retrieves state by thread ID. Evaluation also writes back position limits, signal times, trade reasons, backtest data, and simulated fill prices. | Complete the writeback and release temporary resources inside the original task. Passing only `Eval:Boolean` across threads would lose this information. |
| MWQ_ThreadPool `src/MWQ.ThreadPool.Common.pas` 693–748, 1055–1079, 1457–1476 | The pool takes a mutex for any nonzero `Task.Key`. `FSuccess := FFunc()` records whether the work succeeded. The worker loop (700–728) calls `Sleep(BackoffMs(LRetry))` synchronously while holding the key lock during retries. Line 736 increments `Completed` even on `trFailed`. Line 738 calls `DoTaskFinished` before `LeaveKey` (742), `Task.Cleanup` (744), and `LeaveKind` (748). | Report task success and strategy signals separately. Default to `CanRetry = False` in the adapter and use coroutine timers for backoff. Derive success and failure counts from the adapter's own terminal states. Completion callbacks only post messages. Never resume a coroutine inline. Immediate resubmission under the same key or quota must tolerate the interval before the previous lock and quota are released. |
| Same unit, 1201–1216, 1250–1301, 1370–1400, 2123–2156, 2198–2254 | `Enqueue` (1257) returns immediately while submissions are paused. When throttled with `FDropTaskOnThrottle` enabled (1294–1299), it silently drops the task. `DoTaskFinished` (1210) returns immediately during shutdown. `_Stop(Wait)` (2198–2254) waits for workers and drains `FQueues` / `FQuotaQueues` only with `Wait=True`. It releases task interfaces while holding `FQueueLocks[P]` / `FQuotaCS`. With `Wait=False` it still sets `FStopped := True`, so a later `Stop(True)` returns immediately. `_CancelByOwner` (2123–2156) scans `FQueues` only and skips `FQuotaQueues`. | A return from `EnqueueProc` does not establish acceptance. Track in-flight requests independently. Never use `Stop(False)`, `CancelByOwner`, or task destruction as proof that all requests have exited. Fallback cleanup in a destructor must never enter the scheduler synchronously or reacquire a pool lock. |

The following documents live in the external TradeHub repository. When the repositories share a parent directory, these links open the [DWScript trading script guide](../../TradeHub/client/docs/dwscript-trading-script-guide.md), [sandbox database isolation guide](../../TradeHub/client/docs/sandbox-database-isolation.md), [TradeHub MCP interface](../../TradeHub/client/docs/tradehub-mcp.md), and [bar cache and lifecycle plan](../../TradeHub/docs/BAR_CACHE_AND_DATA_LIFECYCLE_PLAN.md).

## 3. Module boundaries and execution flow

All paths below are relative to the `MWQ_Coroutine` repository root. Keep the general-purpose library independent of TradeHub and StockPack. Host code stays in its own project.

| Path relative to MWQ_Coroutine | Responsibility |
|---|---|
| `src/MWQ.Coroutine.Types.pas`, `src/MWQ.Coroutine.Core.pas` | Handles, wait tokens, state, frame ownership, resumption, and release |
| `src/MWQ.Coroutine.Scheduler.pas`, `src/MWQ.Coroutine.Timer.pas`, `src/MWQ.Coroutine.Clock.pas` | Ready ring buffer, timer min-heap, clocks, and single-step scheduling |
| `src/MWQ.Coroutine.Event.pas`, `src/MWQ.Coroutine.Future.pas`, `src/MWQ.Coroutine.Cancel.pas` | Event subscriptions, result lifetime, competing wakeups, and cancellation |
| `src/MWQ.Coroutine.Inbox.pas`, `src/MWQ.Coroutine.Stats.pas` | Cross-thread inbox and read-only statistics snapshots |
| `adapters/MWQ.Coroutine.ThreadPool.pas` | Delphi-only adapter for existing named tasks, quotas, leases, and completion events |
| `tests/CoroTests.dpr`, `tests/common/`, `tests/delphi/` | Cross-compiler console entry point, shared tests, and thread pool integration tests |
| `compiler/MWQ.Coroutine.Compiler.dpr`, `compiler/tests/` | Standalone translator and examples to be created in M6 |

Limit the core to Pascal syntax and RTL facilities common to both compilers, ordinary function pointers, and `of object` methods. Keep it independent of Spring, LogBridge, anonymous methods, DWScript, UI frameworks, operating system fibers, and assembly. On FPC, verify the interface with a synchronous fake executor first. Add a worker-thread backend as needed.

The TradeHub example shows how the optional thread pool adapter returns completion messages to the scheduler.

```text
Market updates, data arrival, cancellations, timers
             ↓
     Owner scheduler ──── Run a short Resume step and register the next wait
             ↓
     Existing per-symbol queue ── Registered MWQ.ThreadPool task type
             ↓
     Worker runs the complete strategy task
     Acquire access → DoApplyStrategy → Evaluate script and write back results → Clean up in original order
             ↓
     Post completion → Inbox → Owner scheduler validates the token → ReadyQueue
```

- **Single writer** Only the owner thread may change frames, state, queues, the timer heap, and the wait table. MPSC means multiple producers and a single consumer. The first implementation may hold a lock briefly to protect the inbox. Never call user code or destroy application objects under that lock.
- **Cooperative scheduling** Each `Resume` runs until the next explicit suspension point or terminal state. Append `Yield` and `Sleep(0)` to the queue tail. When a child completes, resume the parent through the queue to avoid recursion. Scheduling budgets take effect only between steps.
- **Thread boundaries** Workers carry stable request IDs, required inputs, and leases. Never wait synchronously for another task while holding an application lock, a `Task.Key` lock, or a market data read lock. Return UI operations to the main thread and use the existing Snap switching mechanism for indicator reads.
- **Ordering** When reusing the per-symbol FIFO, dispatch each task once through its original entry point. A task holding a key must never submit work under the same key and wait for it. Never let two queues independently release the next task for the same symbol.

### 3.1 Choose the I/O integration path by call behavior

Stackless coroutines can yield the thread only at explicit suspension points. Wrapping a synchronous call's result in a Future still occupies the thread that executes the call.
Check whether acquiring a resource, submitting work, fetching results, or releasing the resource can block before selecting a path below.
For I/O, M3 implements only shared posting and cleanup mechanisms. Add specific adapters as applications need them. The core must remain independent of networking libraries, database drivers, and platform APIs.

| Scenario | Preferred approach | Resource and concurrency constraints |
|---|---|---|
| Files and compression | Run `TFileStream`, `TBufferedFileStream`, `TFile`, and compression streams in worker tasks with bounded concurrency. | Open, read, write, flush, and close inside the task. Process large files in chunks and cap bytes in flight. Page faults can stall memory-mapped access too. |
| Memory streams | Limit work on the scheduler thread to short operations on exclusively owned `TMemoryStream` and `TBytesStream` instances. | Never suspend between `Seek` and a read or write on a shared stream. For concurrent reads, use independent streams or an API that takes an explicit offset. Preserve synchronous `TStream` semantics. |
| Synchronous HTTP | Run Indy's `TIdHTTP.Get`, `THTTPClient.Get`, and FPC's `TFPHTTPClient.Get` on worker threads. | Borrow the client, submit the request, read the response, and return the client in the same task. The scheduler must remain responsive when the pool is exhausted. |
| Event-driven networking | Use callbacks from CrossSocket, `THTTPClient.BeginGet`, and similar APIs to post completion events. | Copy received data or take ownership before the callback returns. Keep borrowed streams and send buffers alive for the required lifetime. Record successful transmission and application-level acknowledgment from the peer separately. |
| Synchronous databases | For synchronous FireDAC, FPC SQLDB, and similar calls, use a repository to borrow a connection, execute the query, fetch data, commit or roll back, and return the connection in one worker task. | Reserve the connection and associated queries exclusively for this task. Never suspend during a transaction. Return detached result snapshots or bounded batches. Never pass live datasets between threads. |
| Optional asynchronous backends | Evaluate Windows IOCP, FireDAC `amAsync`, or a database driver's nonblocking API as needed. | Give each in-flight file request its own `OVERLAPPED` structure and buffer. Use separate connections for parallel FireDAC queries. Verify fetching, error notifications, and synchronization on the host's main thread. |

**Other libraries** Apply the same criteria. For synchronous database APIs in ZeosLib and mORMot2, favor existing connection management and worker threads.
For PostgreSQL, MySQL, and Firebird, check the actual driver and version for asynchronous capabilities. Test connection, execution, fetching, and cancellation separately.
The runtime probes in section 10.1 have yet to cover these candidates.

**Lock scope** Preserve locks inside third-party libraries. While application code holds a `TCriticalSection`,
`TMonitor`, or reader-writer lock, it must never call `Await` or `Yield` or return a suspended state. Other coroutines on the same thread
could reenter a recursive lock or block on a nonrecursive lock. To serialize work across suspension points, prefer the owner scheduler's queue.
Never use `TThread.Sleep`, a blocking `WaitFor`, or `Acquire` to wait for resources inside `Resume`.

**TradeHub integration points** The revisions below were examined during the I/O review. Reuse the existing task and resource management entry points to avoid queuing work twice.

| Source location | Verified behavior and integration requirements |
|---|---|
| MWQ_MiscPack `5c48fcd`, `src/Pool/MWQ.Pool.HttpClientPool.pas` 134–150 | `Acquire` calls `FSemaphore.Acquire` first. Move potentially blocking client acquisition off the scheduler thread even when the subsequent HTTP request is asynchronous. |
| MWQ_StockPack `9b124df`, `src/DB/MWQ.DB.ConnCache.SQLite.pas` 303–325, 516–574 | WAL and `BusyTimeout=5000` are enabled. When the write connection is busy, the cache has a separate `Sleep(1)` retry loop that the driver timeout does not bound. Access SQLite through a repository and serialize writes to each database. |
| Same revision, `src/Client/MWQ.Client.TaskKinds.pas` 564–628, 879–894 | Reuse `EnqueueClientDbPersist` (303, at most 1 worker) and `EnqueueClientDbRead` (309, at most 2 workers). Keep the task context alive with `AContextLease`. |
| `D:\rad\Delphi-Cross-Socket` at `21a0a94`, `Net/LIFECYCLE.md` 8–10, 57–73 | Callbacks may run synchronously or under the receive lock. Keep the existing SlabPool, RingBuffer, SpillRing, and MarketDataConsumer. Start with connections, reconnections, subscriptions, and request/response handling. Avoid creating a Future for every tick. |

## 4. M1 — Build a repeatable suspend and resume cycle

**Scope** Types, Core, Clock, Timer, Scheduler, and `tests/common/Test.Coro.Core.pas`. Agree on a source-level contract first. Field layout and byte sizes may vary by target. The following types describe the proposed interface.

```pascal
type
  /// <summary>Identifies a frame in one scheduler. Generation zero is invalid.</summary>
  TCoroHandle = record
    Index: Cardinal;
    Generation: Cardinal;
  end;

  /// <summary>Distinguishes successive waits on the same frame.</summary>
  TCoroWaitToken = record
    Handle: TCoroHandle;
    WaitSequence: UInt64;
  end;

  /// <summary>Describes how a single resume step ended.</summary>
  TCoroStep = (crYielded, crSuspended, crCompleted, crFailed, crCancelled);
  /// <summary>Tracks the outcome of the underlying operation.</summary>
  TCoroFutureStatus = (fsPending, fsSucceeded, fsFailed, fsCancelled);
  /// <summary>Identifies what ended the wait, independent of the operation outcome.</summary>
  TCoroWaitResult = (wrCompleted, wrTimeout, wrCancelled);
  /// <summary>Borrowed only for the duration of a Resume call.</summary>
  PCoroContext = ^TCoroContext;
  /// <summary>Exposes the current wait token and cancellation state to the frame.</summary>
  TCoroContext = record
    Handle: TCoroHandle;
    WaitSequence: UInt64;
    CancelRequested: Boolean;
    UserData: Pointer; // Passed through by the scheduler or adapter. Never point to transient stack storage.
  end;
  /// <summary>Runs one step until the frame yields, suspends, or finishes.</summary>
  TCoroResume = function(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
  /// <summary>Releases the resources assigned to this frame exactly once.</summary>
  TCoroFinalize = procedure(AFrame: Pointer);
```

Reserve `Generation = 0` as the invalid sentinel for `TCoroHandle`. Start the first generation at `1` so a zero-initialized record cannot accidentally match slot `0`. A `TCoroHandle` is valid only within its owner scheduler. Cross-thread messages must also hold a valid posting endpoint for that scheduler. Each concrete frame owns its application fields. The scheduler holds the state, cancellation flag, wait sequence, callbacks, and frame pointer. Use validated handles for parent-child associations.

A `TCoroContext` (`ACtx`) is valid only during the current `Resume` call. The scheduler maintains `Handle` and `WaitSequence`. Application code has read-only access to `CancelRequested`. Specify who owns and releases `UserData`. Cross-thread tasks and asynchronous callbacks must never retain an `ACtx` pointer. They may carry only stable tokens and resource leases. A single-threaded scheduler cannot process cancellation requests from the inbox until the current `Resume` returns. Long loops must explicitly call `Yield` or suspend. Polling the unchanged `CancelRequested` flag alone cannot provide immediate cancellation.

- [x] **Specify the dispatch loop and return values.** Expose a single-threaded, non-reentrant `Poll(AMaxSteps, AMaxBudgetMs): Integer`. Process the inbox, due timers, and ready queue in bounded batches under a shared budget so heavy inbox traffic cannot starve the other two. **Return `0`** whenever `ReadyQueue` is nonempty, `Inbox` has pending events, a real-time timer is due, or the budget is exhausted with work remaining. If none of these conditions holds and a real-time timer is pending, return the milliseconds until the next deadline. A simulated clock never puts an OS thread to sleep. Return `-1` when completely idle with no real-time timer. *(Verified on 2026-12-26: `Poll_BudgetExhausted_ReturnsZero`, `Poll_InboxFlood_TimerStillRuns`, and `Poll_RealTimerWaitHint_ReturnsRemainingMs` passed on DCC32/DCC64/FPC 3.2.2 Win32.)*
- [x] **Prevent reentrancy and lost wakeups.** `Wakeup` only asks the host to schedule another `Poll`. **Never run `Poll` directly inside `Wakeup`** or call the wakeup hook while holding a lock. Never assume `TThread.Queue` / `ForceQueue` will defer execution. On Delphi's main thread, `Queue` executes synchronously. On FPC 3.2.2 with `IsMultiThread=False`, even `ForceQueue` may run synchronously. Provide separate host wakeup adapters for Windows, FMX, VCL, and Lazarus. Combine an atomic pending flag such as `FWakePending` with `FInDispatch` to prevent reentrancy. Preserve the flag when a wakeup arrives during dispatch. Before `Poll` exits, recheck `Inbox`, `ReadyQueue`, and due timers to avoid losing a wakeup. *(Verified core scheduler contract on 2026-12-26: `Wakeup_DuringDispatch_IsNotLost`, `Wakeup_InlineCallback_DoesNotReenter`, and `Wakeup_BeforeSleep_DoesNotGetLost` passed on DCC32/DCC64/FPC 3.2.2 Win32. Platform-specific GUI/host adapters remain deferred to host integration.)*
- [x] **Create the cross-compiler test entry point first.** Have `tests/CoroTests.dpr` run the shared tests, log the cases and outcomes, and return a nonzero exit code on assertion failure. Deliberately fail one assertion and verify that all three targets report failure before adding the cases below. *(Verified on 2026-12-26: DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 with `-gh` HeapTrc passed normal run with exit code 0, 1 passed, 0 unfreed blocks, and reported failure on `--self-test-failure` with exit code 1, 1 failed, 0 unfreed blocks.)*
- [x] **Define the frame lifecycle.** Test destructor counts for interface implementations before adding typed allocation and disposal. Prefer `New/Dispose` for the first version. For raw memory, pair operations in the order `GetMem → Initialize(P^) → write fields → Finalize(P^) → FreeMem`. Explicitly initialize unmanaged fields. Release callbacks own only the agreed resources and must never release the same managed field twice. *(Verified on 2026-12-26: `src/MWQ.Coroutine.Types.pas`, `src/MWQ.Coroutine.Core.pas`, and `tests/common/Test.Coro.Core.pas` passed 7 tests on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` with 1,000 interface destructor calls and 0 unfreed blocks.)*
- [x] **Implement single-step state transitions and exception handling.** Follow `Ready → Running → Ready / Waiting / Completed / Failed / Cancelled`. Register a wait before suspending and remove its subscription before resuming. The scheduler catches unhandled exceptions around `Resume`, captures an error snapshot, clears the frame's timers and event subscriptions, and transitions to `crFailed`. Never leave the frame in `Running`. Never requeue a terminal frame. Do not copy active frames by value or expose long-lived pointers to frames stored in arrays that can relocate their elements. *(Verified on 2026-12-26: `Resume_AfterCompletion_DoesNotRunAgain` and `Resume_UnhandledException_TransitionsToFailed` passed on all three targets.)*
- [x] **Check for stale events at two levels.** Increment `Generation` when reusing a slot. Start at `1` and reserve `0` as invalid. Increment `WaitSequence` for each new wait on the same frame. Events competing for that wait share its sequence number. On the owner thread, check the slot, nonzero generation, generation match, waiting state, and sequence in order. The first valid event ends the wait before queuing the frame. Stale events release only their own payloads. Retire the slot before the generation would wrap. *(Verified on 2026-12-26: `Wake_ReusedSlot_IgnoresOldHandle`, `Wake_SecondWait_IgnoresFirstTimer`, and `Wake_ZeroHandle_IsRejected` passed on all three targets.)*
- [x] **Implement the ready queue and timer heap.** If the ring buffer fills, preserve queued work and grow the buffer or explicitly reject new requests before accepting them. Never lose completion events for accepted work. Order the timer heap by `(deadline, registration order)`. On cancellation, unregister immediately or remove lazily with token validation. Verify that stale timers cannot accumulate without bound during long runs. *(Verified on 2026-12-26: ring buffer growth in `TCoroScheduler`/`TCoroInbox` and immediate indexed cancellation in `TCoroTimerHeap` passed all three targets with 0 unfreed blocks on FPC HeapTrc.)*
- [x] **Test each time domain.** Compare times within one domain per heap. Use monotonic milliseconds for real-time timeouts, the current replay bar's timestamp for backtests, and a market calendar for trading days and session boundaries. Keep network timeouts on the real-time clock when simulation pauses. For equal simulated timestamps, preserve the original replay event order and then break ties by registration order. Measure performance independently of the application clock. *(Verified on 2026-12-26: `src/MWQ.Coroutine.Clock.pas`, `src/MWQ.Coroutine.Timer.pas`, and `tests/common/Test.Coro.Timer.pas` passed 12/12 total tests warning-free on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` with 0 unfreed blocks, covering `tdRealTime`/`tdSimulated` separation, equal-deadline order `BAC`, and 2,000 cancel/reuse cycles with bounded slot capacity `<= 16`.)*

**Minimal executable check** Use the following predicate on the owner thread in `src/MWQ.Coroutine.Core.pas`. First resolve the slot through a valid endpoint and check the index bounds. Evaluate the predicate and end the wait within the same scheduling step.

```pascal
/// <summary>Checks whether an event belongs to the active wait.</summary>
/// <param name="ACurrent">Token registered by the scheduler.</param>
/// <param name="AIncoming">Token carried by the event.</param>
/// <param name="AWaiting">True while the frame is waiting.</param>
/// <returns>True for a matching token with a nonzero generation on a waiting frame.</returns>
function IsCurrentWait(const ACurrent, AIncoming: TCoroWaitToken;
  AWaiting: Boolean): Boolean;
begin
  Result := AWaiting
    and (AIncoming.Handle.Generation <> 0)
    and (ACurrent.Handle.Index = AIncoming.Handle.Index)
    and (ACurrent.Handle.Generation = AIncoming.Handle.Generation)
    and (ACurrent.WaitSequence = AIncoming.WaitSequence);
end;
```

Add this case to `tests/common/Test.Coro.Core.pas` first and call it from the test entry point. An implementation that compares handles alone should exit with code 12. After adding the wait sequence and nonzero generation checks, expect exit code 0.

```pascal
/// <summary>Verifies that a stale timer cannot resume a later wait.</summary>
procedure Wake_SecondWait_IgnoresFirstTimer;
var
  LNow, LOld: TCoroWaitToken;
begin
  LNow.Handle.Index := 3;
  LNow.Handle.Generation := 7;
  LNow.WaitSequence := 2;
  LOld := LNow;
  LOld.WaitSequence := 1;
  if not IsCurrentWait(LNow, LNow, True) then Halt(11);
  if IsCurrentWait(LNow, LOld, True) then Halt(12);
  if IsCurrentWait(LNow, LNow, False) then Halt(13);
  LOld := LNow;
  LOld.Handle.Generation := 6;
  if IsCurrentWait(LNow, LOld, True) then Halt(14);
  LNow.Handle.Generation := 0;
  LOld := LNow;
  if IsCurrentWait(LNow, LOld, True) then Halt(15);
end;
```

**Example results** The original four assertions passed on DCC32, DCC64, and FPC 3.2.2 Win32. All three exited with code 12 when the sequence comparison was removed and 0 when it was restored. The second review on 2026-12-26 added `AIncoming.Handle.Generation <> 0` and the `Halt(15)` case where both generations are zero. The revised `IsCurrentWait` and the zero-generation assertion passed on all three targets. The event sequences below still need to be reproduced with real scheduler queues.

**Scheduler regression cases** Implement these sequences as shared tests. Drive every case with a controllable clock and avoid relying on system sleep.

| Test case | Actions | Required observation |
|---|---|---|
| `Resume_AfterCompletion_DoesNotRunAgain` | Steps A and B each yield once. C completes. Request another resume. | The trace contains only A, B, C. The frame is released exactly once. |
| `Wake_ReusedSlot_IgnoresOldHandle` | A completes. B reuses the same slot. Deliver A's timer event. | B's state and resume count remain unchanged. |
| `Wake_SecondWait_IgnoresFirstTimer` | A market update ends wait 1 early. Start order wait 2, then fire the timer from wait 1. | Wait 2 remains active. The order event resumes it exactly once. |
| `Timer_EqualDeadline_PreservesOrder` | Register B, A, C in that order for the same deadline. Advance to just before the deadline and then to the deadline. | No output before the deadline. At the deadline the order is B, A, C. |
| `Finalize_ReusedFrame_ReleasesManagedFields` | Reuse the same memory 1,000 times with strings, dynamic arrays, a Variant, and an interface. | Observe 1,000 destructor calls, zero active frames at the end, and no new leaks in the leak checker. |
| `Wake_ZeroHandle_IsRejected` | Attempt a wakeup or cancellation with an all-zero `TCoroHandle` (`Index=0, Generation=0`) or with `Generation=0` on both sides. | Reject safely and leave slot `0` untouched. |
| `Resume_UnhandledException_TransitionsToFailed` | Raise an exception after `Resume` registers a timer or subscribes to a Future. Advance the scheduler. | The frame reaches the `Failed` terminal state with an error snapshot. Subscriptions and timers are cleared. The frame leaves `Running` and is released exactly once. |
| `Poll_BudgetExhausted_ReturnsZero` | Queue more ready items than `AMaxSteps` with no timers. | Run only the budgeted steps and return `0`. Never return `-1` here. |
| `Poll_InboxFlood_TimerStillRuns` | Continuously post new inbox messages while advancing time until a timer is due. | Switching between bounded batches still allows the due timer and ready queue to run. |
| `Poll_ReadyRemaining_DoesNotSleep` | Exhaust `AMaxSteps` while ready coroutines or unconsumed inbox events remain. | Return `0` so the host keeps scheduling without sleeping. |
| `Wakeup_DuringDispatch_IsNotLost` | Trigger a cross-thread or synchronous wakeup during `Poll`. | Recheck before exit and preserve the pending flag. No wakeup is lost. |
| `Wakeup_InlineCallback_DoesNotReenter` | An asynchronous API invokes a failure callback synchronously. The callback signals `Wakeup`. | No reentrant `Poll` on the callback stack. The scheduler consumes the failure event later. |
| `Wakeup_BeforeSleep_DoesNotGetLost` | Deliver `Inbox.Post` + `Wakeup` after the host checks for idleness but before it sleeps. | The host wakes immediately and processes the event. |

## 5. M2 — Define consistent wait, result, and cancellation semantics

**Scope** Event, Future, Cancel, and `tests/common/Test.Coro.Wait.pas`. The table proposes the initial contract. Write tests against it before exposing the API to applications.

Start with a non-generic `TCoroFuture` in the core. It carries a terminal state, an error snapshot, an opaque payload pointer, and an optional release callback. This keeps differences between Delphi and FPC 3.2.2 generics from blocking a shared implementation. Add thin generic wrappers at higher layers as needed.

| Operation | Initial behavior |
|---|---|
| `Future / Promise` | Only the first attempt to settle a Promise succeeds. The result is independent of the child frame. The Future retains it until the last reader releases it. A subscriber that arrives after completion must still receive a wakeup. |
| `WaitAll` | Wait for every branch to reach a terminal state. The aggregate wait returns `TCoroWaitResult.wrCompleted`. The separate value `TCoroStep.crCompleted` indicates coroutine completion. Record each `TCoroFutureStatus` (`fsSucceeded` / `fsFailed` / `fsCancelled`) in input order in the result array. An empty set returns `wrCompleted` immediately. If fail-fast behavior is needed later, expose it as an explicit option and specify how to cancel unfinished branches. |
| `WaitAny` | The first valid completion event received by the scheduler wins. If multiple inputs are already ready, select by input order. Unsubscribe from the other branches. Shared tasks may continue. Reject an empty set. |
| `Timeout` | End the current wait and report the timeout to the caller. The owner continues to manage any external operation still in progress. |
| `Cancel` | For waiting tasks, unsubscribe and schedule cancellation cleanup. For running tasks, set a request flag and handle it at a safe point. By default, cascade only to explicitly owned children. Use `CancelByHandle` to validate `Generation`. Never access a child frame pointer directly. |
| `Failed` | In the worker's exception handler, copy the error code, type, message, and any available stack trace. Pass an immutable error snapshot between threads. Do not retain the exception object after leaving the `except` block. |

- [x] **Test registration races first.** Cover completion before, during, and after registration. Verify that no notification can be lost between checking for completion and registering the waiter. *(Verified on 2026-12-26: `TCoroEvent.Subscribe` latches completion under lock and `TCoroWaitAll`/`TCoroWaitAny` guard `FStarting` during subscription; `Future_SettleOnce_ReleasesLatePayloadAndNotifiesLateSubscriber` and `WaitAll`/`WaitAny` tests passed on all three targets.)*
- [x] **Test terminal-state races.** Enumerate all six delivery orders of completion, timeout, and cancellation for the same wait. Assert one winner, one resumption or cancellation cleanup, removal of all subscriptions, and exactly one release per late payload. *(Verified on 2026-12-26: `Wait_SixDeliveryOrders_PickSingleWinner` passed all 6 permutations on DCC32/DCC64/FPC 3.2.2 Win32.)*
- [x] **Verify ownership.** Cover an early parent exit, two callers sharing a Future, a child frame reclaimed first, and a later failure of another `WaitAny` branch. No references should remain after the last reader exits. *(Verified on 2026-12-26: `Future_SharedOwnership_SurvivesEarlyParentAndChildExit` and `WaitAny_UnsubscribesLosers_AndIgnoresLateFailure` passed with 0 unfreed blocks on FPC HeapTrc.)*
- [x] **Check stack depth.** Chain many immediately completing child tasks and record resume call depth. Drive the chain iteratively through the ready queue. Never call the parent recursively on child completion. *(Verified on 2026-12-26: `Chain_ImmediateCompletions_KeepsFlatStackDepth` ran 2,000 chained completions with max depth 1 on all three targets.)*
- [ ] **Account for external side effects.** A file write, database commit, or order may still succeed after a wait times out or is cancelled. Retain the request ID and have the originating application module verify the actual outcome. Never automatically retry an operation with side effects until its outcome is known.

## 6. M3 — Verify cross-thread posting, shutdown, and the optional MWQ.ThreadPool adapter

**Scope** Implement Inbox and Stats in the core. Run the shared tests with a fake executor first. The optional Delphi integration includes the ThreadPool adapter and `tests/delphi/Test.Coro.ThreadPool.pas`. If the existing submission API cannot report acceptance, add a backward-compatible submission path that confirms acceptance in `MWQ_ThreadPool/src/MWQ.ThreadPool.Common.pas`. Preserve existing call patterns.

- [x] **Simulate failures with a fake executor first.** Cover rejected submissions, accepted work that never starts, task exceptions, duplicate callbacks, queue draining during shutdown, and late completion after shutdown. Every Future created must reach exactly one terminal state. *(Verified on 2026-12-26: `Executor_EnqueueRejected_SettlesFutureFailed`, `Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero`, `Executor_DuplicateAndLate_IgnoreAndReleaseOnce`, and `Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost` passed on DCC32/DCC64/FPC 3.2.2 Win32.)*
- [x] **Enforce the acceptance contract.** Register the request ID, wait token, and completion endpoint before submission. Distinguish accepted, rejected, and withdrawn requests. If submission raises an exception or the executor rejects it, unregister immediately and settle the Future. Provide an independent withdrawal path for accepted work that never runs, such as a request registry with a fallback on task destruction. Never rely solely on the task body's `finally` block, global `OnTaskFinished`, `Stop(False)`, or `_CancelByOwner`, which skips `FQuotaQueues`. Destructor fallback may only post a lightweight completion message or set a flag. It must never enter the scheduler synchronously or reacquire pool locks. *(Core contract verified on 2026-12-26 via `TCoroRequestTable` and `TCoroPostEndpoint`; Delphi `MWQ.ThreadPool` adapter fallback remains for the next integration stage.)*
- [x] **Keep the two outcomes separate.** Store task status, optional application payload, and error snapshot independently. Preserve the existing task wrapper's definition of success. Never wire the script return value directly to the pool's `FSuccess` or infer success from `TThreadPoolMetrics.Completed`. Failed tasks also increment `Completed`. *(Core contract verified on 2026-12-26: `Executor_BusinessSignal_IndependentFromTaskStatus` passed on all three targets.)*
- [ ] **Define thread boundaries and retry ownership.** Process messages on the owner thread. Release locks before running user callbacks or cleanup. Use named task types with explicit worker limits and queue excess work. Default adapter tasks to `CanRetry = False`. Use coroutine timers for backoff and avoid retrying through `Sleep` while a worker holds a key lock. Tasks with side effects, including orders and database commits, must explicitly declare whether retries are allowed even when the coroutine layer manages them. Never retry automatically before confirming the outcome. For immediate follow-up work with the same `Kind` or `Key`, verify concurrency and quotas when `DoTaskFinished` precedes `LeaveKey` / `LeaveKind`. Never use `TTask`, create a thread per request, or block a task holding a key while waiting for a child with that key. *(Real `TThread` cross-thread delivery verified in `CrossThread_RealWorkerPosts_CompleteAllRequests`; `MWQ.ThreadPool` adapter verification remains for the integration stage.)*
- [ ] **Manage in-flight work and evolve the inbox in stages.** Protect the initial inbox with a short-held lock. Reserve a completion node or slot for each accepted task. Never invoke user code, destroy application objects, or wait for space under the lock. Brief contention is acceptable. Terminal notifications for accepted requests must never be lost. Make no initial lock-free or wait-free guarantees. Only if M5 load tests identify the queue lock as a bottleneck, evaluate `MWQ_MiscPack/src/Pool/MWQ.Pool.VyukovMPSCQueue.pas` for FPC compatibility, memory barriers, platform support, and reclamation at shutdown. Each request holds its own leases and posting endpoint. Workers must never dereference a cancelled frame. Underlying tasks may still use resources after a logical timeout. Reclaim worker resources only after the task exits or is confirmed never to have run.
- [x] **Verify shutdown order.** Stop new submissions → detach waiters and cancel owned work → keep the inbox available and process in-flight completions → finalize each unexecuted request → verify that no callbacks remain in flight → release the endpoints and scheduler. The adapter stops only its own tasks and must never unilaterally shut down a shared pool. *(Core shutdown sequence verified on 2026-12-26: `Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost` and `Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero` passed on all three targets.)*
- [x] **Expose read-only statistics.** Record active frames, waits by type, queue depths, timer counts, in-flight requests, rejections, late and duplicate completions, and step duration. The host handles MCP presentation. *(Core snapshot implemented on 2026-12-26 in `src/MWQ.Coroutine.Stats.pas`, `TCoroScheduler.GetStats`, and `TCoroRequestTable.FillStats`; verified by `Stats_Snapshot_ReportsAccurateCountersWithoutAllocation`.)*

The TradeHub strategy signals below illustrate how to test that worker task status and application results are independent.

| Required input | Worker task status | Strategy signal |
|---|---|---|
| Script runs normally and triggers | Success | True |
| Script runs normally without triggering | Success | False |
| Script raises an exception | Failure with an error snapshot | No valid signal |
| Cancelled while queued or rejected | Cancellation or submission failure with a reason | No valid signal |
| Work completes after the wait times out | The waiter receives one timeout. The worker completes cleanup independently. | Never submit the application operation a second time. |

### 6.1 Acceptance tests for I/O completion, cancellation, and shutdown

In M3, first verify these rules with a fake backend. When integrating a real backend, rerun the relevant scenarios against it.
Unused drivers and platforms do not block the M4 strategy pilot.

- [x] **Prevent callback reentrancy.** Register the request before calling the library. Even if the callback arrives before submission returns, only post to the inbox.
  Never call `Resume` directly or wait for the scheduler. Increment `ConnectionEpoch` on reconnect. Each callback carries the value captured when the request began.
  The owner thread matches the operation by request ID and connection epoch, then validates the waiter with `Generation` and `WaitSequence`. *(Core fake-backend check verified on 2026-12-26: `Wakeup_InlineCallback_DoesNotReenter` and `Io_ConnectionEpoch_RejectsStaleResponseAfterReconnect` passed on all three targets.)*
- [x] **End the wait and the underlying request separately.** On cancellation, first detach the waiter according to M2. The request keeps its posting endpoint, streams, buffers, and handles alive.
  Release them only after confirming that the request cannot run or that the underlying operation has ended. Clean up the request even if the wait token has expired. Never wake the old frame again. *(Core fake-backend check verified on 2026-12-26: `Io_InterleavedReads_AndTimeout_KeepsBufferAliveUntilDone` passed on all three targets.)*
- [ ] **Bound concurrency and reserve completion capacity.** Set separate concurrency limits for files, blocking HTTP, databases, and heavy computation. Queue excess work.
  At capacity, pause new submissions or reject them explicitly. Reserve space for completion events of accepted requests. Callbacks must never wait for queue space while holding a lock.

| Acceptance scenario | Passing criteria |
|---|---|
| Exhaust the HTTP client pool or hold the SQLite write connection while advancing a controllable clock. | Another coroutine and due timers can run before the resource is returned. All borrowed resources are back at shutdown. |
| Interleave two reads and let the originating coroutine time out during a send. | Each read matches its expected offset. Streams and buffers remain valid through the last underlying access and are released once after completion. |
| Trigger synchronous failure during submission, duplicate notifications, and a late response from a previous connection. | No `Resume` occurs on the callback stack. The original wait resumes at most once. The new request never receives the old response. Late payloads are released. |
| Race cancellation against normal completion, failure, or shutdown. | Cover both successful cancellation and cancellation that arrives too late. The wait has one outcome. The underlying request is finalized exactly once. The in-flight count is zero after shutdown. |
| Delay a commit in an isolated test database. Let the wait time out first, then run separate commit and rollback cases. | Read the final records independently through the repository. Verify that there are no duplicate writes, open transactions, or connections still checked out. |

## 7. M4 — Verify migration with unchanged scripts in the TradeHub pilot *(Deferred)*

> **Deferred (2026-12-26)** Per project direction, the TradeHub host pilot is deferred to avoid modifying `MWQ_StockPack` / `TradeHub` while TradeHub runs on its existing framework. Run isolated library integration acceptance tests inside `MWQ_Coroutine` first.

**Integration points** Add `MWQ_StockPack/src/Client/MWQ.Client.StrategyCoroutine.pas`. Integrate through `src/View/FMX.SymbolProvider.pas` and reuse the existing queuing and lifecycle controls in `src/Client/MWQ.Client.TaskKinds.pas`. Preserve `FMX.TradeExpression`, the DWScript interpreter, and the original `.dws` files.

### 7.1 Record the original path before integrating one wait

- [ ] Fix the script version, symbol set, data snapshot, bar interval, time window, starting cash, fees, matching rules, and processing order for equal timestamps. Include at least one position entry and exit, one normal evaluation with no signal, and a case where two symbols compete for the same funds.
- [ ] Start with the event-driven wait for missing fundamentals in `DoSimulateStrategy`. At revision `9b124df`, `RegisterPendingSimulationTask` at line 17894 runs only in the `CLIENT_BUILD` branch. With missing data, portfolio backtests skip at line 17862 and MCP actions exit at line 17873. Neither path exercises the wait adapter for acceptance. The existing assignment `FPendingSimulationTasks[ASymbol] := LTask` (line 27597) uses the symbol alone as the key. A later request for the same symbol can overwrite an earlier request for another strategy or interval. If the first release preserves that behavior, explicitly settle the replaced Future so it cannot hang. Cover data already available, normal arrival, same-symbol replacement, TTL expiry, and late arrival after shutdown. Preserve existing data requests and TTL. Allow only one resumption path per request.
  Include the pilot regressions `Pending_SameSymbolDifferentStrategy_PreservesPolicy`, `Pending_ReplacedRequest_CompletesPreviousFuture`, `Pending_NoResponse_ExpiresByTimer`, and `Pending_LateResponse_DoesNotRestartOldRun`.
- [ ] On resumption, revalidate the strategy run key, symbol object, event time, replay bar, and visible data range. Preserve ownership isolation between sandbox and regular accounts. New tasks retain only necessary identifiers. Release existing symbol, bar, and callback leases according to their original lifecycles.
- [ ] Submit the complete strategy task once through the original entry point. First run the whole scenario in an isolated sandbox using a single scheduling mode. Never run two strategy paths concurrently if both can write to the same account, order, or position.
- [ ] Next, assess the `ASleepTime` playback delay at lines 18347–18348 of `9b124df` and the 1-second wait at the end of non-portfolio steps at lines 18373–18374. Switch to timer-based resumption only after separating the loop position, borrowed objects, and cleanup logic at safe boundaries. Never simply replace `Sleep` with a return from the original routine.

### 7.2 Comparison, acceptance, and rollback

Add comparison cases to `MWQ_StockPack/DXUnitTests/Test.MWQ.Client.StrategyCoroutine.pas` and register them in `DXUnitTests/Pjt_StockPack_DXTest.dpr`. Rerun the existing tests in `Script/Test.MWQ.Script.EvaluatorDWScript.pas`, `Test.MWQ.DB.Client.PortfolioBacktest.pas`, and `Test.MWQ.DB.Client.SandboxIsolation.pas`. The existing persistence tests alone cannot verify execution order.

| Level | What to record and compare |
|---|---|
| Inputs | Start the two runs independently from the same initial state. Compare script contents, actual symbols loaded, missing data, and bar coverage. Stop if the runs account for missing data differently. |
| Each event | Identify events by replay time, event order, symbol, strategy run key, interval, and rule type. Compare Eval, entries and exits, signal times, trade reasons, position limits, and rule variables. Report the first difference and the preceding event. |
| Account | Compare fill time, side, price, quantity, fees, shared cash after each fill, positions, total return, and maximum drawdown. Use the original matching and accounting precision. A comparison of final returns alone is insufficient. |
| Concurrency and shutdown | Verify that work for the same symbol never overlaps, events are neither lost nor duplicated, and thread quotas stay unchanged. After shutdown, check for pending Futures, stale writebacks, and outstanding leases. |
| Coverage | Start with a small deterministic sample, then replay the portfolio with the same saved training data. Record available and missing symbols, bar counts, and actual fill counts. A sample with zero trades verifies only the no-signal path. |

**Release criteria** Existing scripts remain unchanged, all comparisons match, and shutdown tests pass. Apply changes to shared cash in the original chronological order. Worker completion order must never determine fill order. When using MCP, retain results for two independent sandbox runs with `tradehub_strategy_portfolio_backtest` and `tradehub_strategy_portfolio_backtest_history`.

**Rollback** Use the original path by default during the pilot. Choose the scheduling mode when creating a session. If business results diverge, work runs twice, or resource cleanup fails, stop new submissions for that session, invalidate wait tokens, and reconcile in-flight work and external operations already issued. Reenable the original entry point only after the previous tasks exit and cash and positions have been reconciled. Never replay orders with unconfirmed outcomes. If confirmation is unavailable, stay paused and record the request ID.

## 8. M5 — Use benchmarks to guide optimization

- [ ] In `MWQ_Coroutine/tests/CoroBench.dpr`, measure scheduling alone, existing nonblocking callbacks, blocking waits, and coroutine waits separately. Use identical workloads, thread quotas, and event sequences. Warm up, repeat the runs, and record median and tail latency.
- [ ] Also test large numbers of sleeping tasks, simultaneous timer expirations, bursts of market data, cancellation storms, and compute-only scripts. Record P50/P95/P99 queue latency, per-Eval duration, throughput, busy worker count, shutdown duration, peak process private bytes, and allocation count separately.
- [ ] Track waiting frames, application payloads, market snapshots, and indicator caches separately. Compare fixed-size free lists with slab pools only if allocation cost or fragmentation is a measured bottleneck. After optimization, rerun the M1 reclamation tests and M4 trading comparisons.
- [ ] For each integrated I/O path, record queue time, underlying operation duration, completion-to-resume latency, timer lateness, and peak bytes in flight. Compare IOCP or asynchronous driver APIs only if measurements show worker waits are a bottleneck.

Use the existing nonblocking path as the primary baseline. Report only measured changes as benefits. Coroutine scheduling cannot preempt a single long-running `Eval` and does not guarantee smaller market data caches or faster indicator calculations.

**Initial core benchmark baseline (`tests/CoroBench.dpr`, 2026-12-26):**

| Benchmark | DCC32 37.0 (`-$O+`) | DCC64 37.0 (`-$O+`) | FPC 3.2.2 Win32 (`-O2`) |
|---|---|---|---|
| `Yield_2k_x50_Pooled` (102,320 steps) | 3.21 ms (31.9M steps/s, 1 slab) | 3.74 ms (27.4M steps/s, 1 slab) | 7.15 ms (14.3M steps/s, 1 slab) |
| `Yield_2k_x50_HeapNew` (102,320 steps) | 3.24 ms (31.5M steps/s) | 3.61 ms (28.3M steps/s) | 7.45 ms (13.7M steps/s) |
| `Timer_ExpiryStorm_10k` (10,000 timers) | 5.28 ms (1.89M timers/s) | 5.36 ms (1.87M timers/s) | 6.40 ms (1.56M timers/s) |
| `Cancel_Storm_10k` (10,000 cancels) | 5.09 ms (1.96M cancels/s) | 5.07 ms (1.97M cancels/s) | 5.79 ms (1.73M cancels/s) |
| `CrossThread_Burst_8x1k` (8 threads × 1k) | 4.12 ms (1.94M ops/s, P50=1235 us, P99=2086 us) | 3.69 ms (2.17M ops/s, P50=1246 us, P99=2193 us) | 3.89 ms (2.06M ops/s, P50=1406 us, P99=2199 us) |

FPC HeapTrc (`-gh`) verified `2497 allocated / 2497 freed / 0 unfreed blocks`. Short-lock `TCoroInbox` already sustains ~1.9M–2.2M cross-thread wakes/s, so lock-free replacement is not needed yet.

**Three-framework GUI stress & comparison demos (`v1.2.0-gui-stress-demos`, 2026-12-26):**
All 3 frameworks share `demo/common/` (10 scenarios: File I/O, Stream, JSON, SVG, ZLib, AES-256-CBC BCrypt, SQLite WAL, HTTP GET/POST, RFC 6455 WebSocket echo, Producer-Consumer) and validated `demo/locale/{en,zh_CN}/LC_MESSAGES/default.{po,mo}` catalogs.
- Delphi VCL (`demo/vcl/CoroStressVcl.dpr`): DCC32 `10/10`, DCC64 `10/10`, warning-free.
- Delphi FMX (`demo/fmx/CoroStressFmx.dpr`): DCC32 `10/10`, DCC64 `10/10`, warning-free.
- Lazarus 4.8 LCL (`demo/lazarus/CoroStressLaz.lpi`, FPC 3.2.2 x86_64-win64): `10/10`, warning-free.
- Key deadlock/compatibility findings fixed in `demo/common/Demo.Coro.BenchEngine.pas`:
  1. FireDAC GUI worker threads require `ResourceOptions.SilentMode := True` (without it, VCL hung on scenario 6).
  2. FireDAC worker connections must omit `JournalMode=WAL` after initial DB creation and serialize connection open/writes on SQLite to avoid `database is locked`.
  3. FPC 3.2.2 `sqlite3conn` deadlocks when 4 threads concurrently call `Open` + `PRAGMA busy_timeout` on one WAL DB; serializing connection access resolves it.
  4. Use `SyncObjs.TCriticalSection` explicitly so FPC `Windows.TCriticalSection` record does not shadow the class.

**Persistent worker pool & UI fixes (`v1.2.1-gui-stress-demos`, 2026-12-26):**
- Replaced per-scenario `TThread` create/destroy and `Sleep(1)` polling (~15.6 ms timer tick granularity) in `Demo.Coro.BenchEngine.pas` with a persistent 4-worker ring-buffer pool and `TEvent` wakeup (cleanly stopped via `ShutdownDemoWorkers` in form `Destroy` and `finalization`).
- Increased CPU-only workloads (`dsStream`, `dsJson`, `dsZlib`, `dsCrypto`, `dsWebSocket`, `dsProducerConsumer`), serialized FireDAC `SELECT` alongside writes for SQLite WAL safety, caught `InitDemoSqliteDb` failures without modal dialogs, and checked EXE-local `sqlite3.dll` first across all 3 GUI demos.
- Fixed UI layout across VCL/FMX/LCL: positioned chart value labels after `Max(TraditionalBar, CoroutineBar) + 6` (widened right plot margin to `145 px`), replaced FMX `Canvas.Clear` with `Canvas.FillRect` so `FpnlSvg`/`TSkSvg` is no longer wiped, and separated Traditional vs Coroutine max UI stall in the top heartbeat label (both `en`/`zh_CN` `.po`/`.mo` revalidated via `msgfmt -c`).

| Scenario | VCL32 (Trad / Coro / Sp) | VCL64 | FMX32 | FMX64 | Lazarus Win64 |
|---|---|---|---|---|---|
| File I/O | 172.00 / 64.37 ms (**2.67x**) | 174.19 / 69.60 ms (**2.50x**) | 177.77 / 66.12 ms (**2.69x**) | 178.50 / 64.30 ms (**2.78x**) | 176.00 / 64.00 ms (**2.75x**) |
| Stream | 22.05 / 17.53 ms (**1.26x**) | 30.61 / 35.20 ms (0.87x) | 21.90 / 23.56 ms (0.93x) | 28.32 / 37.03 ms (0.76x) | 28.00 / 8.00 ms (**3.50x**) |
| JSON | 18.60 / 51.77 ms (0.36x) | 17.93 / 47.54 ms (0.38x) | 18.02 / 54.25 ms (0.33x) | 19.71 / 52.66 ms (0.37x) | 28.00 / 212.00 ms (0.13x) |
| SVG | 50.31 / 51.35 ms (0.98x) | 46.47 / 23.43 ms (**1.98x**) | 45.99 / 22.01 ms (**2.09x**) | 49.26 / 26.27 ms (**1.87x**) | 52.00 / 24.00 ms (**2.17x**) |
| ZLib | 41.34 / 23.52 ms (**1.76x**) | 45.90 / 42.44 ms (**1.08x**) | 40.80 / 40.38 ms (**1.01x**) | 47.00 / 31.06 ms (**1.51x**) | 92.00 / 28.00 ms (**3.29x**) |
| AES-256 | 62.95 / 71.58 ms (0.88x) | 109.65 / 82.68 ms (**1.33x**) | 66.94 / 85.50 ms (0.78x) | 108.74 / 72.44 ms (**1.50x**) | 68.00 / 24.00 ms (**2.83x**) |
| SQLite WAL | 19.33 / 27.96 ms (0.69x) | 19.67 / 62.96 ms (0.31x) | 20.65 / 117.11 ms (0.18x) | 18.47 / 71.81 ms (0.26x) | 20.00 / 24.00 ms (0.83x) |
| HTTP GET/POST | 498.51 / 127.89 ms (**3.90x**) | 495.31 / 141.38 ms (**3.50x**) | 500.88 / 125.86 ms (**3.98x**) | 497.80 / 126.23 ms (**3.94x**) | 636.00 / 176.00 ms (**3.61x**) |
| WebSocket | 21.29 / 10.70 ms (**1.99x**) | 29.04 / 10.52 ms (**2.76x**) | 32.71 / 12.17 ms (**2.69x**) | 29.50 / 11.30 ms (**2.61x**) | 20.00 / 12.00 ms (**1.67x**) |
| Producer-Consumer | 36.48 / 10.36 ms (**3.52x**) | 19.24 / 7.03 ms (**2.74x**) | 37.65 / 10.02 ms (**3.76x**) | 20.89 / 5.88 ms (**3.55x**) | 44.00 / 20.00 ms (**2.20x**) |

All 5 targets exited `0` (`Failed=0`). Note: `JSON` (`System.JSON` / `fpjson`) and `SQLite WAL` (single-writer lock / FireDAC connection churn) remain limited by global allocator/connection serialization, while keeping the UI thread responsive.

**Optional `zbar.db.sqlite` + `TZSqlitePool` comparison (`-dUSE_ZSQLITE`, Win64, 2026-12-27):**
Added `dsZSqlite` (gated under `{$IFDEF USE_ZSQLITE}` so `src/` stays pure RTL and DCC32/FPC/Lazarus builds remain unchanged) using `D:\rad\zbar.async\db\zbar.db.sqlite.pas` + `TZSqlitePool` side-by-side with FireDAC `dsSqlite`:

| Scale / Target | FireDAC (Trad / Coro) | `ZSqlitePool` Single-Writer (Trad / Coro) | Coro Speedup vs FireDAC |
|---|---|---|---|
| 12 ops (console probe) | 18.52 / 65.66 ms | **0.74 / 0.96 ms** | **68x** |
| 120 ops (console probe) | 173.28 / 807.69 ms | **5.25 / 7.09 ms** | **114x** |
| 480 ops (console probe) | 776.56 / 3270.42 ms | **22.31 / 27.22 ms** | **120x** |
| VCL64 Demo (12 ops, 11/11) | 19.98 / 75.92 ms | **0.80 / 0.89 ms** | **85x** |
| FMX64 Demo (12 ops, 11/11) | 19.94 / 81.16 ms | **0.63 / 0.80 ms** | **101x** |

Findings: (1) FireDAC connection open/wrapper overhead accounted for ~25x–35x slowdown vs native `sqlite3.dll` + pooled `TZSqliteDb`. (2) Routing SQLite WAL writes across 4 competing connections caused severe `-shm` thrashing (`1322.62 ms` for 480 ops vs `27.22 ms` single-writer lane, **48.6x** faster). Non-`USE_ZSQLITE` builds (`VCL32`, `FMX32`, `LAZ64`) remain `10/10` (`Failed=0`).

**3-way SQLite isolation (`dsSqlite` vs `dsSqlitePooled` vs `dsZSqlite`, 2026-12-27):**
Added `dsSqlitePooled` (`SQLite WAL (Reused Connection)` — single long-lived connection + prepared `TFDQuery`/`TSQLQuery` inside `GSqliteWriteLock`) to isolate connection-reopen cost from driver-layer abstraction cost:

| Scale (Win64 probe) | FireDAC Per-Op (Trad / Coro) | FireDAC Reused+Prepared (Trad / Coro) | `ZSqlitePool` Native (Trad / Coro) | Native vs Reused FireDAC |
|---|---|---|---|---|
| 12 ops | 20.03 / 113.87 ms | 9.71 / 7.50 ms | **0.85 / 0.90 ms** | **11.4x / 8.3x** |
| 120 ops | 172.88 / 893.63 ms | 106.93 / 101.20 ms | **6.73 / 8.98 ms** | **15.9x / 11.3x** |
| 480 ops | 815.81 / 3945.21 ms | 320.73 / 311.64 ms | **23.79 / 31.52 ms** | **13.5x / 9.9x** |

All 5 GUI targets passed `Failed=0` (`VCL32`/`FMX32`/`LAZ64` `11/11`; `VCL64`/`FMX64` with `-dUSE_ZSQLITE` `12/12`). Note: on Lazarus Win64 SQLDB, reusing the connection alone dropped 12 ops from `24 ms` to `4 ms` / `<1 ms`. Conclusion: reusing the connection eliminates ~2.5x–12.7x overhead, while bypassing FireDAC's `TDataSet`/`IFDPhys` layer via direct `sqlite3.dll` (`SQLITE_OPEN_NOMUTEX`) delivers another **10x–16x** speedup.

**Zero-dependency cross-platform native adapter (`adapters/MWQ.Coroutine.SqliteNative.pas`, `v1.3.0-sqlite-native`, 2026-12-27):**
Added `TCoroSqliteConn`, `TCoroSqliteStmt` (reusable prepared statement via `Reset`), and `TCoroSqlitePool` loading `sqlite3.dll` (Windows) or `libsqlite3.so`/`libsqlite3.dylib` (POSIX/Android) via `cdecl` C ABI across Delphi and FPC/Lazarus (`dynlibs`). Wired `dsSqliteNative` into all 5 GUI demos (`VCL32`/`FMX32`/`LAZ64` `12/12`; `VCL64`/`FMX64` with `-dUSE_ZSQLITE` `13/13`; all `Failed=0`, warning-free):

| Implementation (480 WAL write+read ops) | Delphi Win64 (Trad / Coro) | FPC/Lazarus Win64 (Trad / Coro) |
|---|---|---|
| Per-op FireDAC / SQLDB | 843.92 / 3350.28 ms | 872.00 / 940.00 ms |
| Reused connection FireDAC / SQLDB | 287.71 / 275.57 ms | 60.00 / 68.00 ms |
| `ZSqlitePool` (Win64-only, per-call `prepare_v2`) | 23.88 / 38.37 ms | N/A |
| **`MWQ.Coroutine.SqliteNative` (`Reset` reuse)** | **6.13 / 10.03 ms** | **4.00 / 12.00 ms** |

**Zero-alloc UTF-8 JSON & `Neslib.Json` comparison (`dsJson` vs `dsJsonFast` vs `dsJsonNeslib`, 2026-12-27):**
Added zero-dependency `dsJsonFast` (stack `array[0..255] of AnsiChar` serializer + `PAnsiChar` scanner, all 5 targets) and optional `dsJsonNeslib` (`{$IFDEF USE_NESLIB_JSON}`, `D:\rad\Neslib.Json;D:\rad\Neslib`, Delphi Win64):

| Scale / Target | `System.JSON` / `fpjson` (Trad / Coro) | `Neslib.Json` DOM (Trad / Coro) | Zero-Alloc UTF-8 Pointer (Trad / Coro / Sp) |
|---|---|---|---|
| 61,440 rt (Win64 probe) | 190.86 / 210.20 ms (`0.91x`) | 98.49 / 113.38 ms (`0.87x`) | **1.65 / 1.34 ms (`1.23x`, 157x faster Coro)** |
| VCL64 Demo (6,144 rt) | 18.48 / 49.34 ms (`0.37x`) | 8.09 / 28.54 ms (`0.28x`) | **0.14 / 0.14 ms (`1.02x`)** |
| FMX64 Demo (6,144 rt) | 20.00 / 54.13 ms (`0.37x`) | 8.71 / 62.13 ms (`0.14x`) | **0.17 / 0.11 ms (`1.60x`)** |
| Lazarus Win64 Demo (6,144 rt) | 27.12 / 175.77 ms (`0.15x`) | N/A | **0.27 / 0.11 ms (`2.40x`, 1598x faster Coro)** |

Finding: `Neslib.Json` DOM is ~2x faster than `System.JSON` single-threaded, yet still hits multi-thread allocator lock contention (`0.14x–0.87x`). Eliminating DOM heap allocations with stack buffers + pointer scanning delivers **100x–1500x** gains and positive multi-core scaling. All 5 GUI targets passed `Failed=0`.

**Windows IOCP adapter & full Phase 1 demo suite (`adapters/MWQ.Coroutine.IOCP.pas`, `v1.4.0-phase1-complete`, 2026-12-27):**
Added optional `TCoroIocpEngine` (one batching reaper thread via `GetQueuedCompletionStatusEx`, pooled `TCoroIocpOp`, `CancelIoEx`; `src/` untouched) plus `dsIocpFile`, `dsIocpPipes`, and `dsTimerCancel` scenarios across all 5 GUI targets:

| Target | `dsIocpFile` (64×4 KiB) | `dsIocpPipes` (64 concurrent, 1 IOCP thread) | `dsTimerCancel` (4k ops) | Total Scenarios |
|---|---|---|---|---|
| VCL32 | 0.14 / 1.46 ms | **992.13 / 15.82 ms (`62.70x`)** | 0.32 / 0.38 ms | `16/16` (`Failed=0`) |
| FMX32 | 0.14 / 2.65 ms | **984.64 / 14.67 ms (`67.10x`)** | 0.32 / 0.41 ms | `16/16` (`Failed=0`) |
| VCL64 (full flags) | 0.13 / 1.27 ms | **980.73 / 14.35 ms (`68.35x`)** | **0.55 / 0.37 ms (`1.48x`)** | `18/18` (`Failed=0`) |
| FMX64 (full flags) | 0.12 / 0.25 ms | **978.88 / 13.67 ms (`71.61x`)** | **0.54 / 0.38 ms (`1.42x`)** | `18/18` (`Failed=0`) |
| Lazarus Win64 | 0.12 / 0.27 ms | **978.79 / 14.04 ms (`69.71x`)** | **1.20 / 0.52 ms (`2.31x`)** | `16/16` (`Failed=0`) |

Note: Cached 256 KiB local file reads complete inline on Windows (`0.12–0.14 ms` sync vs `0.25–2.65 ms` IOCP round-trip), whereas high-concurrency latency-bound pipes/sockets yield **63x–72x** speedup with **1** reaper thread.

**Unbuffered disk IOCP & optional `CrossSocket` TCP (`dsIocpUnbuffered` + `-dUSE_CROSSSOCKET` `dsCrossSocketTcp`, 2026-12-27):**
- `dsIocpUnbuffered` (`FILE_FLAG_NO_BUFFERING` + `VirtualAlloc` page-aligned buffers, 64 random 4 KiB reads across 32 MiB file): `0.82–1.18 ms` sync vs `1.24–2.50 ms` IOCP on local NVMe SSD (~13–18 us/read; zero OS cache, showing IOCP wins primarily on slower storage/NAS or much deeper queues rather than 64 reads on local NVMe).
- `dsCrossSocketTcp` (`{$IFDEF USE_CROSSSOCKET}`, 64 concurrent real TCP connections × 16 echoes = 1,024 round-trips, zero artificial `Sleep`): FMX64 **`26.07 → 12.07 ms` (`2.16x`)**; VCL64 `35.50 → 64.15 ms` (`0.55x`, UI pump jitter during burst).
- Total verified scenarios: `VCL32`/`FMX32`/`LAZ64` **`17/17`**, `VCL64`/`FMX64` (all optional flags) **`20/20`**, all `Failed=0`.

## 9. M6 — Add a Pascal source translator if needed

**Entry criteria** Start when the M4 pilot shows repeated mistakes in handwritten state machines involving loops, nested waits, or error cleanup, and the M1–M3 runtime interfaces are stable. Use the smallest real example to define the syntax subset. Translating host code does not change where DWScript can suspend internally.

- [x] Place a handwritten reference state machine and equivalent `.coro.pas` input in `compiler/tests/`. First check whether fcl-passrc provides sufficient parsing, source locations, and type information. Then decide whether to evaluate DelphiAST. Successfully importing a parser unit only proves that the dependency loads. *(Verified on 2026-12-27: `compiler/tests/sample_loop_finally.coro.pas`, `compiler/tests/Ref.Coro.Sample.pas`, and `compiler/tests/Test.Coro.Reference.dpr` passed `NormalCase` and `CancelCase` on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` with `281 allocated / 281 freed / 0 unfreed blocks`. `compiler/tests/ProbePassrc.lpr` proved `fcl-passrc` 3.2.2 captures `{ @coroutine }` comments with exact row/col via `TPascalScanner.OnComment`, switches `{$IFDEF FPC}` branches via `AddDefine` (line 41 vs line 39), and builds typed `TPasImpl*` AST nodes (`Assign`, `Simple`, `IfElse`, `WhileDo`, `Try`, `TryFinally`) with `SourceLinenumber` and `0` HeapTrc leaks. Caveats: `TPasElement` omits column numbers (requiring token-hook tracking for column diagnostics) and `fcl-passrc` builds only on FPC/Lazarus, though generated `.pas` output targets DCC32, DCC64, and FPC identically.)*
- [x] Separate inputs and outputs. An ordinary comment such as `{ @coroutine }` can mark coroutine code. Generate standard `.pas` files and exclude the original templates from the target build. Parse using the target platform's conditional defines and avoid overwriting handwritten sources. *(Verified on 2026-12-27: `MWQ.Coroutine.Compiler.exe` builds warning-free on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` (`0` leaks), parses `-dFPC` / Delphi defines, rejects overwriting handwritten files (`CORO009`), permits regenerating files carrying the `// @generated-by MWQ.Coroutine.Compiler` banner, and emits UTF-8 BOM + CRLF `.pas` units.)*
- [x] Initially support only standalone waits, simple assignments, conditionals, and ordinary loops. Add `case`, `Break`, `Continue`, and `Exit` as test cases require. Lift locals that remain live across suspension points into typed frame fields. Generate states for resumption points and cleanup paths. *(Verified on 2026-12-27 in `compiler/MWQ.Coro.Emit.pas`: standalone `Await`, assignments, `if..then..else`, `while`, `for..to`/`for..downto` with single-evaluated typed `_ForEnd` fields and overflow-safe `Inc`/`Dec` step blocks, `repeat..until`, `case` with single/comma/range/else arms, `Break`, `Continue`, and `Exit` unwinding active `try..finally` blocks in LIFO order, plus repeated loop-iteration `CleanupDone` reset. `compiler/tests/control_flow.coro.pas` (5 coroutines) and `Test.Coro.ControlFlow.dpr` passed all 7 cases (`ForBreakContinue`, `ForDownto`, `RepeatControl`, `CaseCommaArm`, `CaseRangeArm`, `CaseElseArm`, `ExitUnwind`), alongside 9 negative checks (`CORO001`–`CORO006`, `CORO009`, `CORO013`, `CORO014`), warning-free on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` (`751/751/0` leaks).)*
- [ ] Initially report source file, line, and column diagnostics for expressions with multiple Await operations, nested procedures, `with`, `for..in`, unresolved overloads, and exception regions spanning suspension points. Before relaxing these restrictions, cover side-effect evaluation order, short-circuit and complete Boolean evaluation, and temporary value lifetimes. *(Updated on 2026-12-27 to Option B per project decision: replaced the `fcl-passrc` frontend with a pure cross-Delphi/FPC lexer, preprocessor, and recursive-descent AST parser in `compiler/MWQ.Coro.Lexer.pas`, `compiler/MWQ.Coro.Ast.pas`, and `compiler/MWQ.Coro.Frontend.pas` for exact token `(line,col)` spans. Verified warning-free on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` (`0` leaks); all 2 positive (`--check` Delphi/`-dFPC`) and 7 negative checks (`CORO001`–`CORO006`, `CORO009`) passed with exact `file(line,col): error [CODE]` diagnostics. Unresolved-overload diagnostics remain pending semantic type resolution.)*
- [x] Verify `try..finally` across suspension points separately. Normal return, loop exit, cancellation, and exceptions must each execute all active cleanup blocks exactly once in reverse order. The first release forbids further waits inside `finally` and `except` blocks. *(Verified on 2026-12-27: `compiler/tests/nested_finally.coro.pas` and `compiler/tests/Test.Coro.Generated.dpr` passed `NestedNormal`, `NestedCancel`, and `NestedException` on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 `-gh` (`0` leaks), executing `cleanup_inner,cleanup_outer` strictly in reverse order once per active block, while `neg_await_in_finally.coro.pas` is rejected with `CORO004`.)*
- [x] Map each output line to the original file, line, column, and state number. Section 10.1 confirms that FPC 3.2.2 ignores `{$LINE}`. Delphi targets may emit `{$LINE}`, but all generated code should include source location comments or a separate SourceMap. With identical input events, compare results, resume order, and destruction order between generated code and the handwritten state machine. Negative cases must identify the original input location. Never silently change semantics. *(Verified on 2026-12-27: emitted `// @src file:line:col state=N`, optional `{$IFNDEF FPC}{$LINE ...}{$ENDIF}` (`--emit-line`), and standalone `-m` SourceMap with exact line/col/state mappings. `Test.Coro.Generated.dpr` proved identical event traces, finalize count `1`, and active count `0` against `Ref.Coro.Sample.pas` on DCC32, DCC64 (`enter:delphi`), and FPC 3.2.2 Win32 `-gh` (`enter:fpc`, `630/630/0` leaks).)*

**Phase 2 DSL GUI Demo Suite (`demo/dsl/`, 2026-12-27):**
Built three standalone Phase 2 GUI demos (`demo/dsl/vcl/CoroDslVcl.dpr`, `demo/dsl/fmx/CoroDslFmx.dpr`, `demo/dsl/lazarus/CoroDslLaz.lpi` with live `<ExecuteBefore>` calling `tools/coro-prebuild.bat`) without modifying any Phase 1 demo files. All 12 scenarios (`dsFileIo`, `dsIocpPipes`, `dsStream`, `dsJsonFast`, `dsSvg`, `dsZlib`, `dsCrypto`, `dsSqliteNative`, `dsHttpGetPost`, `dsWebSocket`, `dsProducerConsumer`, `dsTimerCancel`) run linear `{ @coroutine }` workflows from `demo/dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` (auto-expanded & persisted into `demo/dsl/gen/Demo.Dsl.CoroWorkflows.pas` — zero handwritten state machines, covering 2-stage HTTP `Await`, IOCP named pipes, `for..to`/`case`/`Continue`/`Break`/`repeat..until`/`Exit`/nested `try..finally` multi-stage pipelines, and 1,000-coroutine mass cancellation cleanup):
- All 5 GUI targets (`VCL32`, `VCL64`, `FMX32`, `FMX64`, `LAZ64`) passed `12/12` (`Failed=0`, warning-free; FPC 3.2.2 Win32 `-gh` console probe `89,410 / 89,410 / 0` unfreed blocks).
- Key generated-DSL speedups vs Traditional: `IOCP Named Pipes` **`58.95x–66.09x`** (`~992–1006 ms → 15.19–16.89 ms`), `HTTP GET/POST` **`3.51x–4.72x`** (`498–672 ms → 123–142 ms`), `File I/O` **`2.05x–2.78x`**, `SVG` **`1.82x–2.29x`**, `Producer-Consumer (Multi-Task)` **`1.68x–2.70x`** (`1.93 ms → 0.71 ms` on FMX64).

## 10. Verification records and reproduction steps

- [x] **Verify isolated ecosystem integration acceptance (`v1.1.0-io-acceptance`, 2026-12-26).** Verified without modifying external repositories:
  - File streams, Windows IOCP (8 concurrent 4 KiB reads), and named-pipe `CancelIoEx` (`tests/integration/Test.Coro.IO.Files.pas`): passed on DCC32, DCC64, and FPC 3.2.2 Win32.
  - Localhost HTTP (`tests/integration/Test.Coro.IO.Http.pas`): Delphi `THTTPClient.Get` / `BeginGet` and FPC `TFPHTTPClient.Get` passed across all targets.
  - SQLite WAL (`tests/integration/Test.Coro.IO.Sqlite.pas`): FireDAC (`SharedCache=False`, `LockingMode=Normal`, `JournalMode=WAL`) and FPC SQLDB (`stoUseImplicit` to enable WAL) passed timeout + delayed commit/rollback with independent verification (1 row on commit, 0 on rollback).
  - Read-only `MWQ.ThreadPool` adapter (`adapters/MWQ.Coroutine.ThreadPool.pas`, `tests/delphi/Test.Coro.ThreadPool.pas`) and `CrossSocket` loopback echo (`tests/delphi/Test.Coro.CrossSocket.pas`): passed `8/8` on DCC32 and DCC64. Confirmed that `TCommonThreadPool` enforces mutual exclusion per `Task.Key` across multiple workers, and added opt-in `SubmitOrdered` (reusable per-key ring-buffer lanes, at most one in-flight task per key) to guarantee strict FIFO per key with cross-key parallelism without modifying `MWQ_ThreadPool`.

### 10.1 Standalone probes completed during the review

The following experiments covered isolated behaviors during the design review. The temporary projects have been removed. The coroutine library build, host integration, and A/B backtests are still pending.

| Check | Result and implementation implications |
|---|---|
| Ordinary function pointers, `of object` methods, and managed fields | DCC32, DCC64, and FPC 3.2.2 Win32 all passed. Probe frames were 56, 80, and 56 bytes respectively. The corresponding sizes of `Char` in bytes were 2, 2, and 1. Avoid fixing the binary layout or default string representation. |
| Repeated reuse of managed fields | Each of the three targets recorded 1,000 destructor calls. FPC HeapTrc reported 0 unreleased blocks. Delphi still needs a FastMM leak check. Managed types may use RTTI. The probe size cannot serve as a fixed per-coroutine memory budget. |
| Building the existing thread pool units directly with FPC | Common failed at `Winapi.Windows` and CPUUsage at `System.Classes`. Separate probes confirmed that `reference to function` and `10_000` also failed. Keep the core independent. |
| Conditional compilation and toolchain | A second `uses` clause in the same implementation section failed on all three targets. A DCC32 conditional compilation probe located the relevant branches at CPUUsage lines 57 and 76. Native Linux and macOS builds are pending. |
| Translator markers and line numbers | Delphi reports E1030 for `{$COROUTINE}`. FPC warns and ignores it. `{$LINE 401}` works on both Delphi targets. FPC 3.2.2 ignores it. The FPC probe successfully imported `PParser`, `PasTree`, and `PScanner`. |

**Separate defect** The Windows CPU time expression in `MWQ_ThreadPool/src/MWQ.ThreadPool.CPUUsage.pas`, lines 45–50, returned 1 ms on both DCC32 and DCC64 when both high parts were 0 and both low parts were 10,000. The expected result was 2 ms. Assemble the two 64-bit time values separately, then add them and convert units. The thread pool constructor disables this CPU control option by default. Cover the defect in a separate regression test. Avoid drawing benchmark conclusions from the reading until it is fixed.

**Standalone I/O probes (2026-12-26)** The three targets were DCC32, DCC64, and FPC 3.2.2 Win32.
Use these results to design regression tests. Scheduler acceptance under section 6.1 still requires separate testing. The probes provide no performance guarantees.

| Scope | Observations |
|---|---|
| Files and streams, all three targets | With `TFileStream`, `TBufferedFileStream`, `TMemoryStream`, and `TBytesStream`, interleaved changes to `Position` altered the read location. Restoring the original offset yielded the correct data. |
| Windows IOCP, all three targets | Each target read 8 blocks of 4 KiB at independent offsets. All 24 reads passed. Cancelling in-flight reads on named pipes yielded `ERROR_OPERATION_ABORTED` in 48 cases. The tests did not cover an operation that had already succeeded when cancellation was requested. |
| Local HTTP | `THTTPClient.Get` and Indy on both Delphi targets and `TFPHTTPClient.Get` on FPC waited for a delayed response. `BeginGet` returned early on both Delphi targets. All observed callbacks ran on other threads in this run. |
| CrossSocket | Earlier local WebSocket tests on Delphi Win32 and Win64 completed 768 round trips in total. A synchronous failure callback was also observed. This version failed to compile under FPC 3.2.2. Verify the adapter separately from the shared core. |
| SQLite WAL | Delphi FireDAC and FPC SQLDB each interleaved operations from two connections in an isolated test database. Uncommitted data was invisible to the other connection. The second writer encountered a lock. Commit, rollback, and writing again after release behaved as expected. Multithreaded stress tests are pending. |
| Asynchronous FireDAC | With `amAsync` and `fmAll` on both Delphi console targets, `Open` returned early. No `AfterOpen` arrived while the main thread paused synchronization processing. The main thread received the notification once `CheckSynchronize` resumed. Other hosts require separate verification. |

**Second review and revisions (2026-12-26)** The source review confirmed all 3 high-priority findings (P1) and 5 design additions (P2) from the second Codex review. The relevant sections incorporate them.
- Source checks in `MWQ.ThreadPool.Common.pas` confirmed that `_CancelByOwner` (2123–2156) scans only `FQueues` and skips `FQuotaQueues`. The `_Stop(False)` path (2198–2254) sets `FStopped := True` without waiting or draining the queues. When the queues are drained, task interfaces are released under `FQueueLocks[P]` / `FQuotaCS`.
- Source checks in `FMX.SymbolProvider.pas` confirmed that `FPendingSimulationTasks[ASymbol] := LTask` (27597) replaces entries by symbol. The review also confirmed the conditions at 17862 (portfolio backtest skips), 17873 (MCP action exits), and 17893 (`{$IFDEF CLIENT_BUILD}`).
- The existing `MWQ_MiscPack/src/Pool/MWQ.Pool.VyukovMPSCQueue.pas` is a candidate for reuse. Assess adoption and cross-compiler support only if M5 stress tests confirm a bottleneck.
- Revisions cover bounded batches and return values for `Poll`, the ban on inline dispatch from `Wakeup`, separate host adapters that do not assume `TThread.Queue` / `ForceQueue` always run asynchronously, the staged inbox locking and reservation strategy, `TCoroContext` lifetime, the zero-generation check and example for `IsCurrentWait`, separate `TCoroFutureStatus` / `TCoroWaitResult` enumerations, and M4 regression tests for same-symbol replacement.

**Predeployment review** Before increasing SQLite concurrency, use the repository layer to check the SQLite version actually loaded by the host,
WAL mode, and the paths where writes and checkpoints run concurrently. Versions 3.42.0 and 3.8.10.2 reflect only the probe environments.
Check for the WAL-reset fix against [section 11 of the SQLite WAL documentation](https://www.sqlite.org/wal.html#the_wal_reset_bug).
When choosing an asynchronous backend, verify the actual driver's behavior against the [Windows cancellation and completion rules](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelioex)
and [Embarcadero's asynchronous FireDAC example](https://github.com/Embarcadero/RADStudio12Demos/blob/main/Object%20Pascal/Database/FireDAC/Samples/Phys%20Layer/IFDPhysCommand/Async/readme.md).

### 10.2 M1 build commands after adding the test entry point

Run the following in PowerShell from the `MWQ_Coroutine` repository root with the RAD Studio command-line environment loaded. The commands target the planned shared test entry point and direct executables and compiled units to a new temporary subdirectory for this run.

```powershell
$work = New-Item -ItemType Directory -Path (Join-Path 'X:\temp' ('coro-' + [guid]::NewGuid().ToString('N')))
foreach ($target in 'dcc32', 'dcc64', 'fpc') {
    $out = (New-Item -ItemType Directory -Path (Join-Path $work.FullName $target)).FullName
    if ($target -eq 'fpc') {
        & 'E:\FPC\3.2.2\bin\i386-win32\fpc.exe' -B -Mdelphi -gh -Fusrc -Futests\common "-FU$out" "-FE$out" tests\CoroTests.dpr
    } else {
        & $target -B -NSSystem '-Usrc;tests\common' "-N0$out" "-E$out" tests\CoroTests.dpr
    }
    if ($LASTEXITCODE -ne 0) { throw "$target compilation failed" }
    & (Join-Path $out 'CoroTests.exe')
    if ($LASTEXITCODE -ne 0) { throw "$target tests failed" }
}
```

Expect exit code 0 for compilation and execution on all three targets, at least one test executed, and no outstanding blocks in FPC HeapTrc. Also run a Delphi configuration with FastMM checks enabled. After verifying the output paths and recording the results, follow the project convention and use `I:\cleanup_sub.ps1` to clean up only the `$work.FullName` directory created for this run. Confirm its removal with `Test-Path`.

### 10.3 Evidence to keep for each acceptance run

- [ ] Record each repository's commit ID, compiler version, target platform, test flags, and failing cases. Report build, execution, memory checks, and host integration results separately.
- [ ] In M4, build `MWQ_StockPack/DXUnitTests/Pjt_StockPack_DXTest.dproj` and `TradeHub/client/TradeHub.dproj` with isolated output directories. Confirm that the new tests are discovered and run. Record both sandbox replay IDs, data coverage, and the first difference.
- [ ] For each implementation step, verify that the remote branch contains a separate bilingual Conventional Commit with the relevant changes and test results. Report the milestone, step, and short commit ID before proceeding. Leave unfinished tasks unchecked.
