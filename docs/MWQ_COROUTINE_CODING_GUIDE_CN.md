# MWQ_Coroutine 协程编写规范与 API 教学手册

> 面向 **Delphi / FPC 开发者** 与 **AI 编程助手** 的双受众完整参考手册。
> 以下所有签名、参数、枚举、常量与线程安全规则均严格对应 `src/` 与 `adapters/` 实际源码接口。
> `.coro.pas` 转换器命令行、IDE 预构建集成与错误码（`CORO000`–`CORO016`）详见 [MWQ_COROUTINE_COMPILER_GUIDE_CN.md](MWQ_COROUTINE_COMPILER_GUIDE_CN.md)。

---

## 1. 快速选型矩阵

| 目标场景 | 推荐 API / 模式 | 原因 |
|---|---|---|
| 编写清晰的线性异步业务流（`Await`、`try..finally`、`for`/`case`/`repeat`） | `.coro.pas` DSL 模板（`{ @coroutine }`） | 编译器自动降级为池化状态机并按 LIFO 逆序展开清理块。 |
| 无预构建步骤、或极度定制的底层状态机 | 手写 `TCoroResume` + `TCoroBlockPool`（直用运行时 API） | 直接掌控帧布局、等待令牌、定时器与零拷贝指针。 |
| 跨线程返回单个异步结果（含错误快照与引用计数） | `TCoroFuture` | 线程安全一次性定态（`fsSucceeded`/`fsFailed`/`fsCancelled`），`PeekError` 零拷贝读取。 |
| 工作线程在关停期间安全投递完成/取消通知 | `TCoroPostEndpoint` | 将工作线程生命周期与调度器解耦，`Detach` 后安全丢弃迟到事件。 |
| 关联外部 RPC/IO 请求、会话 Epoch、去重与迟到回调 | `TCoroRequestTable` | 带代际校验的 `TCoroRequestId` + Epoch 校验，稳态零堆分配。 |
| 将异步工作投递至 `MWQ.ThreadPool`（仅 Delphi） | `TCoroThreadPoolAdapter.Submit` / `SubmitOrdered` | 同 Key 必须严格 FIFO 时使用 `SubmitOrdered`。 |
| 高等待异步 Windows 命名管道 / Socket / 文件 I/O | `TCoroIocpEngine`（仅 Windows） | 单批收割线程 + `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS` 同步完成快速路径。 |
| 绕过 `TDataSet`/`Variant`/FireDAC 的高速 SQLite 读写 | `TCoroSqliteConn` / `TCoroSqliteStmt` / `TCoroSqlitePool` | 直接 `cdecl` 调用 `sqlite3.dll` / `libsqlite3.so`，复用预处理语句。 |
| 并发等待多个 Future | `TCoroWaitAll` / `TCoroWaitAny` | 非递归、池化分支槽，`WaitAny` 胜出后自动退订其余分支。 |
| 向子协程级联取消 | `TCoroCancelScope` | 仅通过带代际校验的 `TCoroHandle` 取消，不持有子帧指针。 |
| 无 `Sleep` 确定性单元测试 / 历史回放 | `TCoroSimulatedClock`（`tdSimulated`） | 用 `AdvanceBy` 推进虚拟时钟。 |

### 适用与不适用边界

- **显著提速：** 存在真实等待/RTT 的并发 I/O（命名管道、HTTP/WebSocket/TCP、慢磁盘/网络共享盘、多阶段流水线）以及**保障 GUI 主线程流畅响应**（`MaxUiStallMs` 受 `Poll` 预算约束）。
- **无提速（仅调度开销）：** 纯 CPU 密集循环，或 10 µs 以内当场完成的本地内存/缓存命中（如 256 KB 本地 NTFS 缓存读、小体积 DOM JSON），因为没有可重叠的“等待时间”。

---

## 2. 核心执行模型与硬性约束

### 2.1 线程亲和性矩阵

| 分类 | 类型 / 方法 | 规则 |
|---|---|---|
| **仅限所属线程（Owner-thread ONLY）** | `TCoroScheduler`（`Spawn`、`BeginWait`、`AttachWaitTimer`、`ScheduleTimer`、`RegisterWaitCleanup`、`TryWake`、`CancelByHandle`、`IsAlive`、`TryGetState`、`TryGetActiveToken`、`Poll`、`Reserve`、`GetStats`、`Destroy`）、`TCoroBlockPool`、`TCoroTimerHeap`、`TCoroRequestTable`、`TCoroCancelScope`、`TCoroWaitAll.Start/CancelWait`、`TCoroWaitAny.Start/CancelWait` | 只能由创建调度器的唯一线程（如主 UI 线程或专用事件循环线程）调用。 |
| **线程安全（任意线程可调）** | `TCoroScheduler.PostWake`、`TCoroScheduler.PostCancel`、`TCoroScheduler.RequestWakeup`、`TCoroInbox.Post`、`TCoroPostEndpoint`（`AddRef`、`Release`、`PostWake`、`PostCancel`、`StopAccepting`、`Detach`）、`TCoroFuture`（`AddRef`、`Release`、`TrySetSucceeded`、`TrySetFailed`、`TrySetCancelled`、`Subscribe`、`Unsubscribe`、`Status`、`IsSettled`、`Payload`、`Error`、`PeekError`、`WaiterCount`）、`TCoroEvent`、`TCoroIocpEngine`（`SubmitRead`、`SubmitWrite`、`CancelOp`、`WaitDrain`）、`TCoroSqlitePool`（`Acquire`、`Release`、`Shutdown`） | 可在工作线程/IO 线程安全调用；所有用户回调与载荷释放均在锁外执行。 |

### 2.2 不可重入约束

- **禁止**在 `Resume`、`Finalize`、`WaitCleanup`、`TerminalCallback` 或 `WakeupCallback` 内部调用 `TCoroScheduler.Poll`。
- `WakeupCallback` 只能**异步调度**下一次 `Poll`（如 `PostMessage`、`TThread.Queue`、`TEvent.SetEvent`）。
- `Poll` 内置重入保护（`FInDispatch`），违例时会递增 `DispatchReentryBlocked`。

### 2.3 所有权与生命周期约束

1. **只存句柄不存指针：** 跨异步边界只保留 `TCoroHandle` 或 `TCoroWaitToken`，严禁缓存原始帧指针。
2. **`TCoroFuture` 初始 `RefCount = 1`：** 任何需要跨作用域持有的工作线程/消费者必须先 `AddRef`，并在 `finally` 或终结器中精确 `Release` 一次。
3. **`TCoroPostEndpoint` 初始 `RefCount = 1`：** 工作线程启动前 `AddRef`，退出时 `Release`。关停顺序固定为：`StopAccepting` → 等待/取消工作线程 → `Detach` → `Release` → 释放 `TCoroScheduler`。
4. **载荷释放一次保证：** 传给 `TrySetSucceeded`、`TryWake`、`PostWake`、`RegisterRequest` 的 `APayload`，无论正常消费、被拒绝、过期、重复还是 `Detach` 后丢弃，均由 `AReleasePayload`（`ReleasePayloadOnce`）精确释放一次。
5. **帧归还顺序：** 必须在 `AFinalize` 中先清理托管字段（`string`、动态数组、接口）再调用 `TCoroBlockPool.Release`。
6. **异常快照：** 禁止跨线程传递存活的 `Exception` 对象；必须在 `except` 内立刻用 `CaptureErrorSnapshot(E, code)` 拷贝。
7. **禁止 `TTask`：** 后台工作统一走 `MWQ.ThreadPool`（`TCoroThreadPoolAdapter`）或受限工作线程。

### 2.4 跨编译器规范（Delphi Win32/Win64 + FPC 3.2.2）

- 共享单元顶部统一加 `{$IFDEF FPC}{$mode delphi}{$H+}{$ENDIF}`。
- Pascal 源码注释、XML 文档与字面量保持英文；`.pas`/`.dpr`/`.lpr` 保存为 `UTF-8 with BOM + CRLF`。
- 优先使用普通过程回调（`TCoroResume`、`TCoroFinalize`、`TCoroPoolWorkProc`、`TCoroWakeupProc`），避免匿名方法/闭包。
- 避免对 Spring 集合（`IList`/`IDictionary`）使用 `for..in`；先 `ToArray` 快照再用下标循环。
- 未经明确要求不修改 `src/` 与外部仓库；可选适配器统一置于 `adapters/`。

---

## 3. 完整公开 API 参考

### 3.1 `MWQ.Coroutine.Types`

| 符号 | 类型 / 取值 | 用途 |
|---|---|---|
| `TCoroHandle` | `record { Index, Generation: Cardinal }` | 调度器内帧句柄；`Generation = 0` 表示无效。 |
| `TCoroWaitToken` | `record { Handle: TCoroHandle; WaitSequence: UInt64 }` | 区分同一帧上的多次等待，过滤过期唤醒。 |
| `TCoroStep` | `(crYielded, crSuspended, crCompleted, crFailed, crCancelled)` | 单次 `TCoroResume` 执行后的返回状态。 |
| `TCoroFrameState` | `(csReady, csRunning, csWaiting, csCompleted, csFailed, csCancelled)` | 调度器内部帧生命周期状态。 |
| `TCoroFutureStatus` | `(fsPending, fsSucceeded, fsFailed, fsCancelled)` | `TCoroFuture` 的操作结果状态。 |
| `TCoroWaitResult` | `(wrCompleted, wrTimeout, wrCancelled)` | 等待结束原因（与业务结果解耦）。 |
| `TCoroTimeDomain` | `(tdRealTime, tdSimulated)` | 定时器所属时钟域。 |
| `TCoroTimerId` | `UInt64` | 单个定时器堆内带代际校验的定时器 ID。 |
| `TCoroErrorSnapshot` / `PCoroErrorSnapshot` | `record { Code: Integer; ErrorType, Message, StackTrace: string }` | 脱离异常对象、可跨线程安全传递的错误快照。 |
| `TCoroContext` / `PCoroContext` | `record { Handle, WaitSequence, CancelRequested, UserData, WaitResult, WakePayload }` | **仅在当次 `Resume` 调用期间借用**，禁止保存该指针。 |
| `TCoroResume` | `function(AFrame: Pointer; ACtx: PCoroContext): TCoroStep` | 协程单步推进函数。 |
| `TCoroFinalize` | `procedure(AFrame: Pointer)` | 单次帧清理回调。 |
| `TCoroPayloadRelease` | `procedure(APayload: Pointer)` | 单次载荷释放回调。 |
| `TCoroWakeupProc` | `procedure(AUserData: Pointer)` | 普通函数版宿主唤醒钩子（不可重入）。 |
| `TCoroWakeupCallback` | `procedure of object` | 对象方法版宿主唤醒钩子。 |
| `CORO_INVALID_HANDLE` | `(Index: 0; Generation: 0)` | 无效句柄哨兵常量。 |
| `CORO_INVALID_TOKEN` | `(Handle: invalid; WaitSequence: 0)` | 无效等待令牌哨兵常量。 |
| `CORO_INVALID_TIMER_ID` | `0` | 无效定时器 ID 哨兵常量。 |

---

### 3.2 `MWQ.Coroutine.Core`

无状态辅助函数（任意线程安全）。

| 签名 | 语义说明 |
|---|---|
| `function IsHandleValid(const AHandle: TCoroHandle): Boolean;` | `Generation <> 0` 时返回 `True`。 |
| `function HandlesEqual(const ALeft, ARight: TCoroHandle): Boolean;` | 两个句柄均有效且 `(Index, Generation)` 相等时返回 `True`。 |
| `function MakeWaitToken(const AHandle: TCoroHandle; AWaitSequence: UInt64): TCoroWaitToken;` | 组合句柄与等待序号生成令牌。 |
| `function IsCurrentWait(const ACurrent, AIncoming: TCoroWaitToken; AWaiting: Boolean): Boolean;` | 唤醒守卫：仅当处于等待中、代际非零且令牌完全匹配时返回 `True`。 |
| `function CaptureErrorSnapshot(AException: Exception; ACode: Integer = 0; const AStackTrace: string = ''): TCoroErrorSnapshot;` | 在 `except` 块内复制异常类名与消息。 |
| `function MakeErrorSnapshot(ACode: Integer; const AErrorType, AMessage: string): TCoroErrorSnapshot;` | 无需异常对象直接构造错误快照。 |
| `procedure ClearErrorSnapshot(var ASnapshot: TCoroErrorSnapshot);` | 清空错误快照所有字段。 |
| `function IsTerminalFrameState(AState: TCoroFrameState): Boolean;` | `csCompleted`、`csFailed`、`csCancelled` 时返回 `True`。 |
| `procedure FinalizeFrameOnce(var AFrame: Pointer; var AFinalize: TCoroFinalize);` | 先清空指针与回调再执行，防止重入或二次释放。 |
| `procedure ReleasePayloadOnce(var APayload: Pointer; var ARelease: TCoroPayloadRelease);` | 先清空指针与回调再释放载荷。 |

---

### 3.3 `MWQ.Coroutine.Pool`（`TCoroBlockPool`）

所属线程专用固定块 Slab 内存池，追加新 Slab 时已分配块地址始终不变。

| 成员 | 签名 | 说明 |
|---|---|---|
| `Create` | `constructor Create(ABlockSize: NativeUInt; AInitialBlocks: Integer; AGrowable: Boolean = True; AGrowthBlocks: Integer = 0);` | 块大小按指针大小对齐；构造时预分配首个 Slab。 |
| `Acquire` | `function Acquire: Pointer;` | O(1) 获取块；不可扩容且耗尽时返回 `nil`；**不会自动清零**，按需自行 `FillChar`。 |
| `Release` | `procedure Release(ABlock: Pointer);` | O(1) 归还块（忽略 `nil`）；调用前先清理托管字段。 |
| `Reserve` | `procedure Reserve(AMinBlocks: Integer);` | 容量不足时一次性补足。 |
| 属性 | `BlockSize`、`Capacity`、`InUseCount`、`FreeCount`、`PeakInUseCount`、`SlabCount` | 用于泄漏核查与水位监控。 |

---

### 3.4 `MWQ.Coroutine.Clock` 与 `MWQ.Coroutine.Timer`

- **`TCoroMonotonicClock`**：单调递增真实时钟（`tdRealTime`，底层 `GetTickCount64`）。
- **`TCoroSimulatedClock(AInitialMs: Int64 = 0)`**：可控仿真时钟（`tdSimulated`），提供 `SetTimeMs(ATimeMs)` 与 `AdvanceBy(ADeltaMs)`（不允许负数步进）。
- **`TCoroTimerHeap`**：所属线程专用索引最小堆，按 `(DeadlineMs, Order)` 排序：
  - `Schedule(ADeadlineMs, AToken, AUserData = nil): TCoroTimerId`
  - `Cancel(ATimerId): Boolean`
  - `PeekNextDeadline(out ADeadlineMs): Boolean`
  - `PopDue(ANowMs, out AEntry): Boolean`
  - `Clear`、`Reserve(AMinCapacity)`、`Domain`、`Count`、`SlotCapacity`。

---

### 3.5 `MWQ.Coroutine.Inbox`、`MWQ.Coroutine.Event` 与 `MWQ.Coroutine.Stats`

- **`TCoroInbox`**：短锁 MPSC 环形队列（`iekWake`、`iekCancel`、`iekCustom`）。
  - `Post(const AEvent): Boolean`（线程安全；关闭后在锁外释放载荷）
  - `TryPop(out AEvent): Boolean`、`HasPending`、`Close`、`Reserve(AMinCapacity)`、`Count`、`IsClosed`
  - `ReleaseInboxEventPayload(var AEvent)`（一次性释放载荷）
- **`TCoroEvent`**：可复用代际校验等待列表（通知始终在锁外执行）。
  - `Subscribe(AScheduler, AToken, ACallback = nil, AUserData = nil): TCoroSubId`（已触发时立刻通知并返回 `CORO_INVALID_SUB_ID`）
  - `Unsubscribe(ASubId): Boolean`（O(1)）
  - `Signal(AKeepSignaled: Boolean = True): Integer`（返回本次唤醒数）
  - `Reset`、`Reserve(AMinCapacity)`、`WaiterCount`、`IsSignaled`
- **`TCoroStatsSnapshot`**：栈上填充统计快照（`ClearStatsSnapshot(out AStats)`）。

---

### 3.6 `MWQ.Coroutine.Scheduler`（`TCoroScheduler`）

单线程、不可重入无栈协程调度器，统一管理帧槽、就绪环、跨线程收件箱与双时钟域定时器。

| 方法 | 签名 | 线程安全 | 语义 / 场景 |
|---|---|---|---|
| `Create` | `constructor Create(ARealClock: TCoroClock = nil; ASimClock: TCoroClock = nil; AOwnsClocks: Boolean = False);` | 所属线程 | `ARealClock = nil` 时创建默认单调时钟；测试可传入 `TCoroSimulatedClock`。 |
| `SetWakeupCallback` | `procedure SetWakeupCallback(ACallback: TCoroWakeupProc; AUserData: Pointer = nil);` | 初始化 | 在锁外触发宿主唤醒，**禁止**内部调用 `Poll`。 |
| `SetTerminalCallback` | `procedure SetTerminalCallback(ACallback: TCoroTerminalProc; AUserData: Pointer = nil);` | 初始化 | 帧终止并完成清理后触发一次。 |
| `Reserve` | `procedure Reserve(ASlotCapacity: Integer; AReadyCapacity: Integer = 0; AInboxCapacity: Integer = 0; ATimerCapacity: Integer = 0);` | 所属线程 | 热循环前预分配各类环形缓冲与堆。 |
| `Spawn` | `function Spawn(AFrame: Pointer; AResume: TCoroResume; AFinalize: TCoroFinalize; AUserData: Pointer = nil): TCoroHandle;` | 所属线程 | 登记帧并入队等待下次 `Poll` 启动。 |
| `BeginWait` | `function BeginWait(const AHandle: TCoroHandle; out AToken: TCoroWaitToken): Boolean;` | 所属线程 | 切为 `csWaiting` 并分配唯一递增 `WaitSequence`。 |
| `AttachWaitTimer` | `function AttachWaitTimer(const AToken: TCoroWaitToken; ADeadlineMs: Int64; ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;` | 所属线程 | 给当前等待挂载超时定时器；唤醒/取消时自动撤销。 |
| `ScheduleTimer` | `function ScheduleTimer(ADeadlineMs: Int64; const AToken: TCoroWaitToken; ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;` | 所属线程 | 安排绑定指定令牌的独立定时器。 |
| `RegisterWaitCleanup` | `function RegisterWaitCleanup(const AToken: TCoroWaitToken; ACleanup: TCoroWaitCleanupProc; AData: Pointer): Boolean;` | 所属线程 | 等待因唤醒、超时、取消或异常结束时在所属线程回调清理。 |
| `TryWake` | `function TryWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult; APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | 所属线程 | 所属线程直接唤醒；令牌过期返回 `False` 并释放载荷一次。 |
| `CancelByHandle` | `function CancelByHandle(const AHandle: TCoroHandle): Boolean;` | 所属线程 | 代际校验后取消当前等待或置位 `CancelRequested`。 |
| `PostWake` | `function PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult; APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | **任意线程** | 线程安全投递唤醒事件并触发宿主唤醒钩子。 |
| `PostCancel` | `function PostCancel(const AHandle: TCoroHandle): Boolean;` | **任意线程** | 线程安全投递取消请求并触发宿主唤醒钩子。 |
| `IsAlive` / `TryGetState` / `TryGetActiveToken` | 查询方法 | 所属线程 | 安全查询带代际校验的句柄状态。 |
| `RequestWakeup` | `procedure RequestWakeup;` | **任意线程** | 触发宿主唤醒但不内联执行 `Poll`。 |
| `Poll` | `function Poll(AMaxSteps: Integer = 64; AMaxBudgetMs: Integer = 0): Integer;` | 所属线程 | 有界处理收件箱、到期定时器与就绪帧；返回 `0`（仍有可执行工作）、`>0`（距下次实时定时器的毫秒数）或 `-1`（完全空闲）。 |
| `GetStats` | `procedure GetStats(out AStats: TCoroStatsSnapshot);` | 所属线程 | 栈上导出统计快照（零堆分配）。 |
| 属性 | `Inbox`、`ActiveCount`、`ReadyCount`、`InboxPendingCount`、`RealTimerCount`、`SimTimerCount`、`WakePending`、`DispatchReentryBlocked`、`InboxProcessedCount`、`TimerFiredCount`、`StepsExecutedCount`、`WakeupSignalsCount` | 所属线程（只读） | 运行态诊断与循环退出条件。 |

---

### 3.7 `MWQ.Coroutine.Future`（`TCoroFuture`、`TCoroWaitAll`、`TCoroWaitAny`）

#### `TCoroFuture`（线程安全、引用计数，初始 `RefCount = 1`）

| 成员 | 签名 | 语义说明 |
|---|---|---|
| `Create` | `constructor Create(AInitialWaiters: Integer = 8);` | 创建挂起态 Future（`RefCount = 1`）。 |
| `AddRef` / `Release` | `function AddRef/Release: Integer;` | 原子增减引用，归零时销毁并释放内部载荷。 |
| `TrySetSucceeded` | `function TrySetSucceeded(APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;` | 仅首次定态生效；失败时载荷仍被精确释放一次。 |
| `TrySetFailed` | `function TrySetFailed(const AError: TCoroErrorSnapshot): Boolean;` | 记录脱离异常的错误快照。 |
| `TrySetCancelled` | `function TrySetCancelled: Boolean;` | 设为 `fsCancelled`。 |
| `Subscribe` | `function Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken; ACallback: TCoroNotifyProc = nil; AUserData: Pointer = nil): TCoroSubId;` | 挂起订阅；若已定态则立刻通知并返回 `CORO_INVALID_SUB_ID`。 |
| `Unsubscribe` | `function Unsubscribe(ASubId: TCoroSubId): Boolean;` | O(1) 退订（清理/取消路径必调）。 |
| `PeekError` | `function PeekError: PCoroErrorSnapshot;` | 定态后返回只读错误快照指针（零拷贝；未定态返回 `nil`）。 |
| 属性 | `Status`、`IsSettled`、`Payload`、`Error`、`WaiterCount` | 状态与结果读取。 |

#### `TCoroWaitAll` / `TCoroWaitAny`（所属线程协调器）

- `Reserve(AMinCapacity)`：预分配分支槽。
- `Start(AScheduler, AToken, AFutures, out AImmediate): Boolean`
  - `TCoroWaitAll`：全部已定态时 `AImmediate = True`（空数组立刻成功）；唤醒后用 `GetStatuses(var AStatuses)` 取回状态。
  - `TCoroWaitAny`：任一已定态时 `AImmediate = True`（空数组返回 `False`）；读取 `HasWinner`、`WinnerIndex`、`WinnerStatus`，胜出后自动退订其他分支。
- `CancelWait`：仅退订未触发分支，不取消底层共享 Future。

---

### 3.8 `MWQ.Coroutine.Request`（`TCoroPostEndpoint`、`TCoroRequestTable`）

- **`TCoroPostEndpoint`**（线程安全、引用计数，初始 `RefCount = 1`）：
  - `Create(AScheduler)`、`AddRef`、`Release`、`StopAccepting`、`Detach`、`PostWake`、`PostCancel`、`IsActive`、`IsAccepting`。
  - **关停顺序：** `StopAccepting` → 等待/取消工作线程 → `Detach` → `Release` → `Scheduler.Free`。
- **`TCoroRequestTable`**（所属线程，带代际校验 `TCoroRequestId`）：
  - `Reserve(AMinCapacity)`、`AdvanceEpoch: Cardinal`（使旧连接/会话响应失效）
  - `RegisterRequest(AToken, AFuture, AContextPtr = nil, AReleaseContext = nil): TCoroRequestId`
  - `RejectRequest(ARequestId, AError): Boolean`
  - `CompleteRequest(ARequestId, AEpoch, AStatus, APayload = nil, AReleasePayload = nil): Boolean`
  - `FailRequest(ARequestId, AEpoch, AError): Boolean`
  - `CancelRequest(ARequestId): Boolean`
  - `RecordLateCompletion`、`FinalizeUnstarted: Integer`、`FillStats(var AStats)`
  - 属性：`CurrentEpoch`、`InFlightCount`、`RejectedCount`、`CancelledCount`、`LateCompletionCount`、`DuplicateCompletionCount`。

---

### 3.9 `MWQ.Coroutine.Cancel`（`TCoroCancelScope`）

所属线程子协程句柄跟踪器（不持有子帧指针）：
- `Create(AInitialCapacity = 8)`、`Reserve(AMinCapacity)`
- `AddChild(AScheduler, AChild)`（若作用域已取消则立即 `CancelByHandle`）
- `CancelAll(AScheduler): Integer`（返回成功接受取消的存活子协程数）
- `Reset`、`IsCancelled`、`ChildCount`。

---

### 3.10 可选适配器（`adapters/`）

#### `MWQ.Coroutine.ThreadPool`（仅 Delphi；不修改 `MWQ.ThreadPool`）

- `TCoroPoolWorkProc = procedure(AWorkCtx: Pointer; out APayload: Pointer; out ARelease: TCoroPayloadRelease);`
- `TCoroThreadPoolAdapter`：
  - `Create(APool: TCommonThreadPool; AKind: Integer; AOwnerId: UIntPtr = 0)`
  - `RegisterKind(AName, AMaxWorkers, ARateCapacity = 0, ARateRefillPerSec = 0, ADefaultPriority = 0)`
  - `Submit(AEndpoint, AFuture, AToken, AKey, AWork, AWorkCtx = nil, AReleaseWorkCtx = nil, ACanRetry = False): IThreadTask`：并发提交，`CanRetry` 默认 `False`（重试退避交给协程定时器）。
  - `SubmitOrdered(...)`：通过 `TCoroOrderedGate` **严格按 `AKey` 保证 FIFO 顺序**（同一 Key 同一时刻最多 1 个任务在池中执行，不同 Key 仍可并发）。
  - `CancelQueuedOrdered: Integer`：取消尚未提交进底层线程池的排队任务。
- 注意：不要持有调度器锁调用 `Submit`/`SubmitOrdered`；调用方负责 `APool` 生命周期。

#### `MWQ.Coroutine.SqliteNative`（跨平台：Windows `sqlite3.dll`、POSIX/Android `libsqlite3.so`、macOS `libsqlite3.dylib`）

- `TCoroSqliteConn`：`Open(ADbPath, ALibraryPath = '', ABusyTimeoutMs = 5000, ASingleThreadOwned = True)`（单线程独占时启用 `SQLITE_OPEN_NOMUTEX`）、`Close`、`Exec(ASql)`、`Prepare(ASql): TCoroSqliteStmt`、`BeginTransaction`、`Commit`、`Rollback`、`Changes`、`LastError`、`IsOpen`、`Handle`。
- `TCoroSqliteStmt`：`Reset`、`ClearBindings`、`BindInt64`/`BindDouble`/`BindText`/`BindNull`（**1-based** 参数下标）、`StepRaw`、`ExecStep`、`StepRow`、`ColumnIsNull`/`ColumnInt64`/`ColumnDouble`/`ColumnText`（**0-based** 列下标）、`Handle`。
- `TCoroSqlitePool`：`Create(ADbPath, ALibraryPath = '', AMaxSize = 1, ABusyTimeoutMs = 5000)`、`Acquire`、`Release(var AConn)`、`Shutdown`、`MaxSize`（默认 `MaxSize = 1` 适配 WAL 单写者）。

#### `MWQ.Coroutine.IOCP`（仅 Windows）

- `TCoroIocpEngine`：
  - `Create(AInitialOps: Integer = 128)`：启动单个批量收割线程（`GetQueuedCompletionStatusEx`）。
  - `AssociateHandle(AHandle: THandle): Boolean`：绑定重叠句柄并尝试启用 `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS`（内置 4096 上限白名单按句柄跟踪，防重复完成与无界增长）。
  - `SubmitRead` / `SubmitWrite(AHandle, ABuffer, ALength, AOffset, AEndpoint, AToken, AFuture, ADoneEvent = nil, ATag = 0): PCoroIocpOp`：若同步返回成功且已启用跳过模式则直接内联完成，否则由收割线程回传。
  - `CancelOp(AOp): Boolean`（`CancelIoEx`）、`ReleaseOp(var AOp)`（仅在 `Completed = 1` 后调用）、`WaitDrain(ATimeoutMs = 5000): Boolean`、`Shutdown`。
  - **关停顺序：** `WaitDrain` → `Shutdown` → 逐个 `ReleaseOp` → 释放缓冲 → `CloseHandle`。

---

## 4. 完整编程示例（可直接复用）

### 示例 1：`.coro.pas` DSL 线性业务流（推荐）

在 `Order.Workflow.coro.pas` 中编写（构建前由 IDE 自动展开到 `coro_gen/Order.Workflow.pas`）：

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
    Scheduler: TCoroScheduler;   // Must be resolvable by compiler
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
        Exit;                   // Automatically unwinds try..finally (LIFO)
      end;
      ReleaseOrderFuture(LFut);
    end;
    MarkOrderFailed(AInput.Ctx, 'All retry attempts failed');
  finally
    ReleaseOrderFuture(LFut);   // Synchronous cleanup only (no Await allowed)
    FinishOrderTask(AInput.Ctx);
  end;
end;

end.
```

普通业务单元 `uses Order.Workflow;` 后直接调用自动生成的入口函数：

```pascal
LHandle := SpawnOrderSubmitWorkflow(LInput);
```

### 示例 2：手写状态机（直用运行时 API，含超时与清理）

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
        LFrame^.Scheduler.AttachWaitTimer(LFrame^.Token,
          GetNowMs + 5000, tdRealTime);
        LFrame^.SubId := LFrame^.Future.Subscribe(LFrame^.Scheduler, LFrame^.Token);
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

### 示例 3：跨线程完成通知（`TCoroPostEndpoint` + `TCoroFuture`）

```pascal
// Owner thread before spawning worker:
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

// Strict shutdown order on owner thread:
LEndpoint.StopAccepting;
WaitForWorkersToExit;
LEndpoint.Detach;
LEndpoint.Release;
LScheduler.Free;
```

### 示例 4：多路并发等待（`TCoroWaitAll` / `TCoroWaitAny`）

```pascal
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
// WaitAny: check HasWinner, WinnerIndex, WinnerStatus.
// Always call CancelWait / Free during finalize or cleanup.
```

### 示例 5：同 Key 严格顺序（`TCoroThreadPoolAdapter.SubmitOrdered`）

```pascal
LAdapter := TCoroThreadPoolAdapter.Create(LPool, KIND_DB_WRITE);
LAdapter.RegisterKind('CoroDbWrite', 4);
// Same AKey runs strictly FIFO; different keys still run concurrently:
LAdapter.SubmitOrdered(LEndpoint, LFut1, LTok1, LSymbolKey, @DoWriteWork, LCtx1, @FreeCtx);
LAdapter.SubmitOrdered(LEndpoint, LFut2, LTok2, LSymbolKey, @DoWriteWork, LCtx2, @FreeCtx);
LAdapter.CancelQueuedOrdered;
LAdapter.Free;
```

### 示例 6：仿真时钟确定性测试（`TCoroSimulatedClock`）

```pascal
LClock := TCoroSimulatedClock.Create(0);
LSched := TCoroScheduler.Create(nil, LClock, True);
try
  LSched.Poll(64, 0);
  LClock.AdvanceBy(5000);   // No Sleep needed
  LSched.Poll(64, 0);
finally
  LSched.Free;
end;
```

### 示例 7：GUI 宿主事件循环接入（VCL / FMX / LCL）

```pascal
procedure OnWakeup(AUserData: Pointer);
begin
  // Non-reentrant: notify host loop only; never call Poll here!
  PostMessage(HWND(AUserData), WM_CORO_WAKE, 0, 0);
end;

// In WM_CORO_WAKE or idle handler on owner thread:
LSched.Poll(64, 8); // Bounded step count + 8 ms frame budget
```

### 示例 8：Windows IOCP 重叠 I/O（`TCoroIocpEngine`）

```pascal
LIocp := TCoroIocpEngine.Create(64);
try
  if not LIocp.AssociateHandle(LPipeOrFileHandle) then
    raise Exception.Create('AssociateHandle failed');
  LOp := LIocp.SubmitRead(LPipeOrFileHandle, LBuf, 64, 0,
    LEndpoint, LToken, LFuture, nil, 0);
  // Wait for coroutine resume or future settlement...
  LIocp.WaitDrain(3000);
finally
  LIocp.Shutdown;
  LIocp.ReleaseOp(LOp);
  LIocp.Free;
  CloseHandle(LPipeOrFileHandle);
end;
```

### 示例 9：原生 SQLite3 预处理语句复用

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
      LStmt.BindInt64(1, I);    // 1-based
      LStmt.BindText(2, 'val'); // 1-based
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

## 5. 反模式与常见踩坑清单

| ❌ 错误写法 | ✅ 正确写法 |
|---|---|
| 在 `WakeupCallback` 或 `Resume` 内调用 `LSched.Poll` | 只通知宿主事件循环（`PostMessage`/`TEvent.SetEvent`），在调度线程外层调用 `Poll`。 |
| 未 `AddRef` 就把 `TCoroFuture` / `TCoroPostEndpoint` 传给工作线程 | 提交前 `AddRef`，工作线程退出前精确 `Release` 一次。 |
| 跨 `Await` 缓存 `PCoroContext` 或子协程帧指针 | 值拷贝进自身帧结构；只保存 `TCoroHandle` / `TCoroWaitToken`。 |
| 用 `TTask.Run` 执行协程异步工作 | 改用 `TCoroThreadPoolAdapter`（`MWQ.ThreadPool`）或受限工作线程。 |
| 同 Key 有顺序依赖却用 `Submit` | 改用 `SubmitOrdered`（`TCoroOrderedGate`）。 |
| 跨线程直接传递存活的 `Exception` 实例 | 在 `except` 内用 `CaptureErrorSnapshot(E, code)` 转为值快照。 |
| 未 `WaitDrain` + `Shutdown` 就释放 IOCP 缓冲或 `CloseHandle` | 严格按 `WaitDrain` → `Shutdown` → `ReleaseOp` → 释放缓冲 → `CloseHandle`。 |
| 在 `.coro.pas` 的 `try..finally` 内写 `Await`，或让 `try..except` 跨越 `Await` | 保持 `finally` 同步（`CORO004`）；`Await` 恢复后检查 `Status`/`PeekError`（`CORO006`）。 |
| 多个工程共同扫描并写入同一个 `..\gen\` 目录 | 谁拥有谁展开到自己的 `coro_gen/`；消费方只 `uses` 对方的 `coro_gen/`。 |
| `TCoroSqliteStmt` 忘记 `Reset` 或把 `Bind*` 当 0-based | `Bind*` 为 **1-based**，`Column*` 为 **0-based**；循环间必调 `Reset` + `ClearBindings`。 |

---

## 6. AI 编程助手自检清单

- [ ] 未使用 `TTask`；异步后台任务全部走 `MWQ.ThreadPool` 或受限工作线程。
- [ ] 所有仅限所属线程的 API（`TCoroScheduler.Poll/Spawn/CancelByHandle`、`TCoroBlockPool`、`TCoroRequestTable`、`TCoroCancelScope`）仅在调度器所属线程调用。
- [ ] 跨线程移交的每个 `TCoroFuture`、`TCoroPostEndpoint` 均成对 `AddRef` / `Release`。
- [ ] 每个 `APayload` 均配有单次释放回调 `AReleasePayload` 或在全部出口（成功/失败/超时/取消/关停）精确释放一次。
- [ ] `WakeupCallback` 不重入 `Poll`。
- [ ] 关停顺序严格满足：`StopAccepting` → 等待工作线程（`WaitDrain`）→ `Detach` → `Release` → `Scheduler.Free` → 释放池与句柄。
- [ ] `.coro.pas` 遵循编译器规则（`{ @coroutine }`、可解析 `TCoroScheduler`、无 `with`/`for..in`/嵌套过程、`finally`/`except` 内无 `Await`、跨包 `unit` 名全局唯一）。
- [ ] 共享单元含 `{$IFDEF FPC}{$mode delphi}{$H+}{$ENDIF}`，英文注释与字面量，`UTF-8 BOM + CRLF`。
- [ ] 未对 Spring 集合使用 `for..in`。
- [ ] 已在目标编译器上零警告验证通过（DCC32/DCC64 及 FPC `-gh` 0 泄漏）。
