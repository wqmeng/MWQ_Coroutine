# MWQ.Coroutine 通用无栈协程库实施计划

[英文主文档](MWQ_COROUTINE_IMPLEMENTATION_PLAN.md)

> **当前进度**　**重大里程碑 `v1.1.0-io-acceptance` 已达成——进入第二阶段前暂停。** 第一阶段纯无栈协程运行库内核（`v1.0.0-runtime-core`：`43/43` 核心测试）及隔离的常用库异步对接验收（`CoroIoTests.dpr`：DCC32 `8/8`、DCC64 `8/8`、FPC 3.2.2 Win32 `7/7`；`CoroDelphiTests.dpr`：DCC32 `5/5`、DCC64 `5/5`）均已在不修改外部仓库的前提下通过验收。**M4 TradeHub 宿主试点暂缓**，以保持 TradeHub 原框架稳定运行。现已暂停等待确认进入第二阶段（M6 Pascal 源码转换器）。第 10.1 节记录的是独立探针结果。
>
> **维护约定**　自 2026-12-26 起，协程库的开发进度、验收结果与计划修订统一以本仓库的英文主文档为准，本中文补充版同步维护。TradeHub 原计划已归档，迁入时的完整原文见提交 `8c4eea1`。

按里程碑推进，按需使用 `executing-plans`。每项先写失败用例，再实现并记录验证结果，验收通过后勾选对应任务。修订计划时，在本仓库的 Git 提交说明中记录原因和影响范围。

每个实施步骤验证通过后，按[项目规则](../AGENTS_CN.md)自动提交并推送，确认远程分支已包含该提交后再开始下一步。

**目标**　在 Delphi 和 Lazarus/FPC 之间共用一套无栈调度内核。应用按需接入线程池、文件、网络和数据库。核心与共同测试可在没有 TradeHub、MWQ_StockPack 和 MWQ_ThreadPool 的环境中独立构建、运行。

**架构**　每个调度器由一个所属线程驱动。外部执行器通过适配器接收工作，完成后向所属调度器投递事件。第二阶段根据真实业务需求，把受限的 Pascal 协程语法转换成同一套运行库可执行的状态机。

**验证基线**　Delphi 13 DCC32 / DCC64 37.0、FPC 3.2.2 Win32 Delphi 模式。核心测试使用普通 Pascal 断言。Lazarus IDE、其他目标平台、可选适配器和宿主集成分别验收。

---

## 1. 交付顺序与退出条件

| 阶段 | 交付 | 进入下一步的条件 |
|---|---|---|
| 第一阶段 M1 | 单线程调度、帧、句柄、定时器、模拟时钟 | 三个编译目标都能运行相同测试，过期唤醒无效，资源只释放一次 |
| 第一阶段 M2 | Future、组合等待、超时、取消、错误传播 | 任意完成顺序下，每次等待只恢复一次，每个任务只有一个终态 |
| 第一阶段 M3 | 跨线程投递、I/O 接入约束、停机和统计，单独验证可选线程池适配器 | 阻塞任务不拖停调度，拒绝入队、取消、清队及迟到回调都能收尾 |
| 第一阶段 M4 | TradeHub 宿主试点，验证数据就绪等待及完整策略任务接入 | 同一批沙箱数据逐事件对照一致，且能安全切回旧路径 |
| 第一阶段 M5 | 性能评估及按需优化 | 记录延迟、占用和吞吐量，只有可复现的瓶颈才引入复杂内存池 |
| 第二阶段 M6 | 可选的 Pascal 源码转换器 | 生成代码与手写状态机的事件轨迹一致，错误可定位到源文件 |

**第一阶段可以独立交付。** 先完成可复用运行库和一条真实业务路径。第一版不做有栈切换、工作窃取、通用协程局部变量字典、DWScript 内核改造或脚本替换。只要手写状态机易于维护，就可以暂缓 M6。

## 2. TradeHub 试点与可选适配器的接入约束

TradeHub 是首个宿主试点。该试点通过 `MWQ.ThreadPool` 执行完整业务任务，保留现有 DWScript 脚本、策略执行顺序、资金和持仓语义，使用宿主的 DUnitX 工程验收。试点涉及的股票、账户、回放和界面规则由宿主实现。

核查基线原为 TradeHub `75a1246`、MWQ_StockPack `8a20706` 和 MWQ_ThreadPool `26066d9`；2026-12-26 文档审核时仓库当前 HEAD 为 TradeHub `98aaf83`、MWQ_StockPack `9b124df`、MWQ_ThreadPool `26066d9`、MWQ_MiscPack `5c48fcd`（已复核 `FMX.SymbolProvider.pas` 第 7.1 节行号与 `MWQ.ThreadPool.Common.pas`）。下表的行号用于定位当时的源码，实施前按符号复核当前分支。

| 仓库与源码位置 | 已核对的行为 | 实施约束 |
|---|---|---|
| MWQ_StockPack `src/Client/MWQ.Client.TaskKinds.pas` 396–529、855–870 | 客户端按 `ASymbolKey` 串行排队。实时 300 的上限为 8，模拟 301 的上限为 1 | 保留同一股票对象的 FIFO 及任务配额。组合回测另有任务类型 310 |
| MWQ_StockPack `src/View/FMX.SymbolProvider.pas` 9220–9253、9820 起 | 入队键为 `UIntPtr(ASymbolItem)`。执行前取得股票租约及 Provider、Market 访问权，`DoApplyStrategy` 遍历策略 | 同一股票上的不同策略仍须按原顺序执行。不要把业务索引 `SymbolID + StrategyID` 直接改作并发键 |
| MWQ_StockPack `src/Script/MWQ.Script.EvaluatorBase.pas` 172–237 | `GCurrentScriptEvaluationFrame` 为 `threadvar`，进入和退出时维护帧链 | `BeginEvaluation` 到 `EndEvaluation` 期间保持同一工作线程，禁止挂起 |
| MWQ_StockPack `src/Script/MWQ.Script.EvaluatorDWScript.pas` 1417–1514 | `EvaluateBooleanCompiled` 同步执行 `BeginProgram → Eval → EndProgram` | 保持现有脚本入口、异常路径和执行器清理顺序 |
| MWQ_StockPack `src/Strategy/FMX.TradeExpression.pas` 770–784、3103–3236 | `GetThreadExecutionState` 按线程 ID 取状态。求值后还回写仓位限制、信号时间、交易原因、回测数据及模拟成交价 | 在原任务内完成回写和临时资源回收。只跨线程传递 `Eval:Boolean` 会遗漏这些信息 |
| MWQ_ThreadPool `src/MWQ.ThreadPool.Common.pas` 693–748、1055–1079、1457–1476 | 非零 `Task.Key` 加互斥锁。`FSuccess := FFunc()` 表示工作是否成功。Worker 循环（700–728）在持有键锁期间同步执行 `Sleep(BackoffMs(LRetry))` 重试；736 行在 `trFailed` 时仍递增 `Completed`；738 行 `DoTaskFinished` 早于 `LeaveKey`（742）、`Task.Cleanup`（744）与 `LeaveKind`（748）触发 | 任务成功与策略信号分开传递；适配器默认 `CanRetry = False`（退避交回协程定时器）；成败统计以适配器自身终态为准。完成回调只投递消息，不内联恢复协程，且同键/同配额立即再提交要容忍旧锁与配额释放窗口 |
| 同一单元 1201–1216、1250–1301、1370–1400、2123–2156、2198–2254 | 暂停接收时 `Enqueue`（1257）直接返回，限流且 `FDropTaskOnThrottle` 为真时（1294–1299）静默丢弃；停机时 `DoTaskFinished`（1210）直接返回。`_Stop(Wait)`（2198–2254）仅在 `Wait=True` 时等待 Worker 并清空 `FQueues` / `FQuotaQueues`（且在持有 `FQueueLocks[P]` / `FQuotaCS` 期间释放任务接口），而 `Wait=False` 仍会置 `FStopped := True`，导致后续再次调用 `Stop(True)` 直接退出。`_CancelByOwner`（2123–2156）仅遍历 `FQueues`，不遍历 `FQuotaQueues` | `EnqueueProc` 返回不能证明任务已被接收。适配器禁止依赖 `Stop(False)`、`CancelByOwner` 或任务析构证明所有请求已退出，须维护独立在途跟踪表；析构兜底不得同步进入 Scheduler 或再次获取线程池锁 |

以下资料位于外部 TradeHub 仓库。两个仓库放在同一父目录时，可直接打开 [DWScript 交易脚本指南](../../TradeHub/client/docs/dwscript-trading-script-guide.md)、[沙箱数据库隔离](../../TradeHub/client/docs/sandbox-database-isolation.md)、[TradeHub MCP 接口](../../TradeHub/client/docs/tradehub-mcp.md) 和 [Bar 缓存与生命周期](../../TradeHub/docs/BAR_CACHE_AND_DATA_LIFECYCLE_PLAN.md)。

## 3. 模块边界与执行路径

以下路径均相对于 `MWQ_Coroutine` 仓库根目录。通用库不反向引用 TradeHub 或 StockPack。宿主代码留在对应项目中。

| 路径（相对 MWQ_Coroutine） | 职责 |
|---|---|
| `src/MWQ.Coroutine.Types.pas`、`src/MWQ.Coroutine.Core.pas` | 句柄、等待令牌、状态、帧所有权、恢复与释放 |
| `src/MWQ.Coroutine.Scheduler.pas`、`src/MWQ.Coroutine.Timer.pas`、`src/MWQ.Coroutine.Clock.pas` | 就绪环形队列、定时最小堆、时钟和单步调度 |
| `src/MWQ.Coroutine.Event.pas`、`src/MWQ.Coroutine.Future.pas`、`src/MWQ.Coroutine.Cancel.pas` | 事件订阅、结果生命周期、等待竞争和取消 |
| `src/MWQ.Coroutine.Inbox.pas`、`src/MWQ.Coroutine.Stats.pas` | 跨线程收件队列、只读统计快照 |
| `adapters/MWQ.Coroutine.ThreadPool.pas` | Delphi 专用适配器，绑定现有命名任务、配额、租约及完成事件 |
| `tests/CoroTests.dpr`、`tests/common/`、`tests/delphi/` | 跨编译器控制台入口、共同测试、线程池集成测试 |
| `compiler/MWQ.Coroutine.Compiler.dpr`、`compiler/tests/` | M6 才创建的独立转换工具及样例 |

核心仅使用两套编译器共用的 Pascal 语法、RTL、普通函数指针或 `of object`。核心不依赖 Spring、LogBridge、匿名方法、DWScript、界面框架、系统 Fiber 或汇编。FPC 先用同步假执行器验证接口，按实际需要另接工作线程后端。

下图以 TradeHub 为例，展示可选线程池适配器如何把完成消息送回调度器。

```text
行情、数据到达、取消、定时器
             ↓
     所属 Scheduler ──── 短步骤 Resume，注册下一次等待
             ↓
     原有按股票排队入口 ── MWQ.ThreadPool 的已注册任务类型
             ↓
     工作线程执行完整策略任务
     获取使用权 → DoApplyStrategy → 脚本求值及业务回写 → 按原顺序清理
             ↓
     投递完成消息 → Inbox → 所属 Scheduler 验证令牌 → ReadyQueue
```

- **单一写入者**　只有所属线程修改 Frame、状态、队列、定时堆和等待表。MPSC 表示多生产者、单消费者，第一版可用短锁保护收件队列。锁内不调用用户代码，不析构业务对象。
- **协作式调度**　一次 `Resume` 只运行到下一个显式暂停点或终态。`Yield` 和 `Sleep(0)` 排到队尾，子任务完成也经队列恢复父任务，避免递归调用。调度预算只能在步骤之间生效。
- **跨线程边界**　工作线程携带稳定的请求标识、必要的输入及租约。禁止持有业务锁、`Task.Key` 或行情读锁同步等待另一个任务。界面操作交回主线程，指标读取遵循现有 Snap 切换。
- **顺序边界**　复用现有股票 FIFO 时，由原入口派发任务一次。禁止在已持有同键的任务内再提交同键工作并等待，也不要让两套队列分别放行同一股票的下一笔任务。

### 3.1 按调用方式选择 I/O 接入路径

无栈协程只能在显式暂停点让出线程。同步调用即使返回值包装成 Future，仍会占用执行它的线程。
先查清借用资源、提交、取结果和释放各步是否会阻塞，再选择下表中的路径。
M3 只实现共用的投递与收尾机制。具体适配器随业务接入，核心不依赖网络库、数据库驱动或平台 API。

| 场景 | 首选路径 | 资源与并发约束 |
|---|---|---|
| 文件与压缩 | `TFileStream`、`TBufferedFileStream`、`TFile` 及压缩流交给有并发上限的工作任务 | 打开、读写、刷新、关闭均在任务内完成。大文件分块并限制在途字节数，内存映射也可能因缺页停顿 |
| 内存流 | 独占的 `TMemoryStream`、`TBytesStream` 只在调度线程做短操作 | 不在共享流的 `Seek` 与读写之间挂起。并发读取用独立流或明确偏移量的读取接口，保留原 `TStream` 同步语义 |
| 同步 HTTP | Indy `TIdHTTP.Get`、`THTTPClient.Get`、FPC `TFPHTTPClient.Get` 由工作线程执行 | 客户端借用、请求、读取响应和归还在同一任务内。池满时调度器仍能运行 |
| 事件式网络 | CrossSocket、`THTTPClient.BeginGet` 等通过回调投递完成事件 | 接收数据在回调返回前复制或取得所有权。按接口约定保活借出的流和发送缓冲。发送成功与对端业务确认分别记录 |
| 同步数据库 | FireDAC、FPC SQLDB 等同步调用由 Repository 在一个工作任务内完成借连接、查询、取数、提交或回滚、归还 | 独占本次连接及关联查询，事务内不挂起。返回脱离连接的结果快照或有界批次，禁止跨线程传递活动数据集 |
| 可选异步后端 | 按需评估 Windows IOCP、FireDAC `amAsync` 或数据库驱动的非阻塞接口 | 每个在途文件请求独占 `OVERLAPPED` 和缓冲区。FireDAC 并行查询使用独立连接，验证取数、错误通知和宿主主线程的同步处理 |

**其他库按同一规则评估。** ZeosLib、mORMot2 的同步数据库接口优先复用连接管理和工作线程。
PostgreSQL、MySQL、Firebird 按实际驱动及版本核对异步能力，分别测试连接、执行、取数和取消。
这些候选库尚未纳入第 10.1 节的运行验证。

**线程锁的使用范围。** 保留第三方库内部的锁。业务代码持有 `TCriticalSection`、
`TMonitor` 或读写锁时，禁止执行 `Await`、`Yield` 或返回挂起状态。同一线程上的其他协程
可能重入递归锁，也可能被非递归锁阻塞。需要跨暂停点串行时，优先使用所属调度器的排队机制。
禁止在 `Resume` 内用 `TThread.Sleep`、阻塞式 `WaitFor` 或 `Acquire` 等待资源。

**TradeHub 接入点。** 以下为 I/O 复核时的版本。沿用原有任务及资源管理入口，避免重复排队。

| 源码位置 | 已核对的行为与接入要求 |
|---|---|
| MWQ_MiscPack `5c48fcd`，`src/Pool/MWQ.Pool.HttpClientPool.pas` 134–150 | `Acquire` 先调用 `FSemaphore.Acquire`。即使后续使用异步 HTTP，也要把可能阻塞的借用移出调度线程 |
| MWQ_StockPack `9b124df`，`src/DB/MWQ.DB.ConnCache.SQLite.pas` 303–325、516–574 | 已启用 WAL 和 `BusyTimeout=5000`。写连接被占用时，缓存另有 `Sleep(1)` 重试循环，驱动超时不限制该循环。SQLite 通过 Repository 访问，同一库串行写入 |
| 同版 `src/Client/MWQ.Client.TaskKinds.pas` 564–628、879–894 | 复用 `EnqueueClientDbPersist`（303，最多 1 个工作线程）与 `EnqueueClientDbRead`（309，最多 2 个），用 `AContextLease` 保活任务上下文 |
| `D:\rad\Delphi-Cross-Socket` 的 `21a0a94`，`Net/LIFECYCLE.md` 8–10、57–73 | 回调可能同步触发或处于接收锁内。保留现有 SlabPool、RingBuffer、SpillRing 和 MarketDataConsumer，优先接入连接、重连、订阅及请求响应，避免逐 Tick 创建 Future |

## 4. M1　先跑通一个可重复的暂停与恢复周期

**改动范围**　Types、Core、Clock、Timer、Scheduler 和 `tests/common/Test.Coro.Core.pas`。先约定源码契约，字段排列和字节数可随编译目标变化。以下类型是拟议接口。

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

`TCoroHandle` 以 `Generation = 0` 保留为无效句柄哨兵，首次分配从 `1` 开始，避免零初始化记录误中槽位 `0`。`TCoroHandle` 只在所属 Scheduler 内有效。跨线程消息还要持有指向该调度器的有效投递端点。业务字段归具体 Frame 所有，调度器持有状态、取消标志、等待序号、回调及 Frame 指针。父子关联使用受校验的句柄。

`TCoroContext`（`ACtx`）仅在本次 `Resume` 调用期间有效：`Handle`、`WaitSequence` 由 Scheduler 维护，`CancelRequested` 对业务侧只读，`UserData` 须明确所有者及释放责任。跨线程任务与异步回调禁止保存 `ACtx` 指针，只允许携带稳定令牌与资源租约。因单线程 Scheduler 在当前 `Resume` 退出前无法处理 Inbox 中的取消请求，长循环必须主动 `Yield` / 挂起让出，不能仅轮询静态 `CancelRequested` 期望实时取消。

- [x] **约定驱动循环与返回值契约。** Scheduler 暴露单线程非重入的 `Poll(AMaxSteps, AMaxBudgetMs): Integer`，对 Inbox、到期定时器和 ReadyQueue 分别做有限批次处理并共享预算（防止高频 Inbox 投递饿死定时器或就绪队列）。返回契约如下：`ReadyQueue` 非空、`Inbox` 尚有待处理事件、存在已到期实时定时器，或预算耗尽且仍有工作时，**必须返回 `0`**；仅当上述均为空且存在未来到期的实时定时器时，返回距离到期的毫秒数（模拟时钟不驱动 OS 线程休眠）；完全空闲且无实时定时器时返回 `-1`。*(2026-12-26 验收：`Poll_BudgetExhausted_ReturnsZero`、`Poll_InboxFlood_TimerStillRuns` 与 `Poll_RealTimerWaitHint_ReturnsRemainingMs` 在 DCC32/DCC64/FPC 3.2.2 Win32 通过。)*
- [x] **约定防重入与防丢失唤醒。** `Wakeup` 仅负责向宿主请求安排下一轮 `Poll`，**禁止在 `Wakeup` 内直接执行 `Poll`**，且不得在持锁状态下调用。禁止依赖 `TThread.Queue` / `ForceQueue` 必然异步延迟执行（Delphi 主线程调用 `Queue` 会同步执行；FPC 3.2.2 在 `IsMultiThread=False` 时即使 `ForceQueue` 也可能同步执行）。Windows、FMX、VCL、Lazarus 各自实现宿主唤醒适配器。配合原子待处理标志（如 `FWakePending`）与 `FInDispatch` 防重入：调度中收到唤醒须保留标志，且 `Poll` 退出前必须复查 `Inbox` / `ReadyQueue` / 到期定时器，避免唤醒丢失。*(2026-12-26 验收核心调度契约：`Wakeup_DuringDispatch_IsNotLost`、`Wakeup_InlineCallback_DoesNotReenter` 与 `Wakeup_BeforeSleep_DoesNotGetLost` 在三个目标通过；具体 GUI/宿主适配器留待宿主集成。)*
- [x] **先做跨编译器测试入口。** `tests/CoroTests.dpr` 调用共同测试。断言失败返回非零退出码，测试入口记录所运行的用例与结果。故意让一条断言失败，验证三个目标都能报告失败，再接入下面的用例。*(2026-12-26 验收：DCC32 37.0、DCC64 37.0、FPC 3.2.2 Win32 `-gh` HeapTrc 常规运行退出码 0、1 通过、0 泄漏块；`--self-test-failure` 退出码 1、1 失败、0 泄漏块。)*
- [x] **建立帧生命周期。** 先测接口析构计数，再实现带类型的分配与回收。第一版优先 `New/Dispose`。使用原始内存时按 `GetMem → Initialize(P^) → 写入字段 → Finalize(P^) → FreeMem` 成对处理。显式初始化普通字段。释放回调只负责约定范围内的资源，不能再对同一托管字段重复释放。*(2026-12-26 验收：`src/MWQ.Coroutine.Types.pas`、`src/MWQ.Coroutine.Core.pas` 与 `tests/common/Test.Coro.Core.pas` 在 DCC32 37.0、DCC64 37.0、FPC 3.2.2 Win32 `-gh` 均通过 7 项测试，1,000 次接口析构且 0 泄漏块。)*
- [x] **实现单步状态转换与异常兜底。** `Ready → Running → Ready / Waiting / Completed / Failed / Cancelled`。挂起前登记等待，恢复前解除对应订阅。Scheduler 在调用 `Resume` 外层捕获未处理异常，记录错误快照，清理该帧已登记的定时器与事件订阅，并转入 `crFailed`（禁止帧滞留 `Running`）。终态不得重新入队。活跃 Frame 不按值复制，不放进会搬迁元素的数组后长期外借指针。*(2026-12-26 验收：`Resume_AfterCompletion_DoesNotRunAgain` 与 `Resume_UnhandledException_TransitionsToFailed` 在三个目标通过。)*
- [x] **实现两级过期检查。** 槽位复用递增 `Generation`（从 `1` 开始，`0` 为无效哨兵），同一帧每次新等待递增 `WaitSequence`。所有竞争同一次等待的事件共用该序号。在所属线程依次检查槽位、非零代数、代数匹配、等待状态和序号。首个有效事件先结束本次等待，再入队。旧事件只释放自身载荷。代数将回绕时退役该槽位。*(2026-12-26 验收：`Wake_ReusedSlot_IgnoresOldHandle`、`Wake_SecondWait_IgnoresFirstTimer` 与 `Wake_ZeroHandle_IsRejected` 在三个目标通过。)*
- [x] **实现就绪队列和定时堆。** 环形队列满时保留任务并扩容或明确拒绝尚未接收的新请求，已接收的完成事件不得丢失。定时堆按 `(到期时间, 登记顺序)` 排序，取消时解除登记，或延迟移除并校验令牌。长时间运行要验证失效定时器不会无限累积。*(2026-12-26 验收：`TCoroScheduler`/`TCoroInbox` 环形队列扩容与 `TCoroTimerHeap` 索引即时取消在三个目标通过，FPC HeapTrc 0 泄漏块。)*
- [x] **按时间域测试。** 每个堆只比较同一时间域。实时超时使用单调毫秒，回测使用当前回放 Bar 的时间戳，交易日与开收盘使用市场日历。模拟时间暂停时，网络超时仍由实时端处理。相同模拟时刻先遵循原回放事件顺序，再用登记顺序打破平局。性能计时独立于业务时钟。*(2026-12-26 验收：`src/MWQ.Coroutine.Clock.pas`、`src/MWQ.Coroutine.Timer.pas` 与 `tests/common/Test.Coro.Timer.pas` 在 DCC32 37.0、DCC64 37.0、FPC 3.2.2 Win32 `-gh` 均零警告通过 12/12 测试、0 泄漏块，覆盖 `tdRealTime`/`tdSimulated` 域隔离、同截止时刻 `BAC` 顺序及 2,000 次取消复用且槽位容量 `<= 16`。)*

**最小可执行断言**　在 `src/MWQ.Coroutine.Core.pas` 的所属线程路径使用以下判定。调用前先从有效端点定位槽位并检查索引范围，随后判定和结束等待要在同一次调度步骤内完成。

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

在 `tests/common/Test.Coro.Core.pas` 中先加入以下用例，由测试入口调用。暂时只比较句柄时预期退出码为 12，增加等待序号及非零代数检查后退出码应为 0。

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

**示例实测**　原 4 项断言版本已在 DCC32、DCC64 和 FPC 3.2.2 Win32 通过（去掉等待序号比较均以 12 退出，恢复后以 0 退出）。2026-12-26 二次复评已确认并补充 `AIncoming.Handle.Generation <> 0` 与 `Halt(15)` 双方零代数用例，修正后的 `IsCurrentWait` 与零代数断言已在二次复评中通过三个编译目标验证。仍要用真实调度队列复现下表中的事件顺序。

**调度回归用例**　以下事件序列可直接实现为共同测试。所有用例用可控时钟推进，不依赖系统休眠。

| 用例 | 操作 | 必须观察到 |
|---|---|---|
| `Resume_AfterCompletion_DoesNotRunAgain` | 步骤 A、B 各让出一次，C 完成，再次请求恢复 | 轨迹仅有 A、B、C，释放一次 |
| `Wake_ReusedSlot_IgnoresOldHandle` | A 完成，B 复用同一槽位，再投递 A 的定时器 | B 状态和恢复计数不变 |
| `Wake_SecondWait_IgnoresFirstTimer` | 行情提前完成等待 1，开始订单等待 2，随后触发等待 1 的定时器 | 仍在等待 2，订单事件只恢复一次 |
| `Timer_EqualDeadline_PreservesOrder` | 按 B、A、C 登记同一到期时刻，推进到到期前及到期时 | 到期前无输出，到期后为 B、A、C |
| `Finalize_ReusedFrame_ReleasesManagedFields` | 同一内存循环 1,000 次，含字符串、动态数组、Variant 和接口 | 析构 1,000 次，结束后活跃帧归零，泄漏工具无新增泄漏 |
| `Wake_ZeroHandle_IsRejected` | 传入全零 `TCoroHandle`（`Index=0, Generation=0`）或双方均为 `Generation=0` 尝试唤醒或取消 | 安全拒绝，槽位 `0` 不受影响 |
| `Resume_UnhandledException_TransitionsToFailed` | 在 `Resume` 已登记定时器或 Future 订阅后抛出异常并推进调度器 | 帧进入 `Failed` 终态并生成错误快照，订阅与定时器均已清理，不滞留 `Running`，只释放一次 |
| `Poll_BudgetExhausted_ReturnsZero` | ReadyQueue 数量大于 `AMaxSteps` 且无定时器 | 仅执行预算内步骤并返回 `0`，不得返回 `-1` |
| `Poll_InboxFlood_TimerStillRuns` | 持续向 Inbox 投递新消息的同时推进定时器到期 | 有限批次切换后到期定时器及 ReadyQueue 仍能执行 |
| `Poll_ReadyRemaining_DoesNotSleep` | `AMaxSteps` 用尽后仍有就绪协程或未消费 Inbox 事件 | 返回 `0` 让宿主继续调度，不进入休眠 |
| `Wakeup_DuringDispatch_IsNotLost` | 在 `Poll` 执行期间触发跨线程/同步唤醒 | 退出前复查并保留待处理标志，无丢失唤醒 |
| `Wakeup_InlineCallback_DoesNotReenter` | 异步接口同步触发失败回调并经 `Wakeup` 通知 | 回调栈内无 `Poll` 重入，失败事件随后仍被消费 |
| `Wakeup_BeforeSleep_DoesNotGetLost` | 宿主检查空闲后、真正休眠前收到 `Inbox.Post` + `Wakeup` | 宿主立刻醒来并处理该事件 |

## 5. M2　统一等待、结果和取消语义

**改动范围**　Event、Future、Cancel 和 `tests/common/Test.Coro.Wait.pas`。下表为推荐的第一版契约，按此编写测试后再开放给业务。

核心层优先提供非泛型 `TCoroFuture`（携带终态、错误快照、不透明载荷指针及可选释放回调），避免 Delphi 与 FPC 3.2.2 之间的泛型细节差异阻塞内核共用；上层按需叠加薄泛型包装。

| 操作 | 第一版行为 |
|---|---|
| `Future / Promise` | Promise 只允许首次终结成功。结果独立于子 Frame，由 Future 保有到最后一个读取者释放。先完成再订阅也必须唤醒 |
| `WaitAll` | 等待全部分支终结，聚合等待返回 `TCoroWaitResult.wrCompleted`（区别于表示协程结束的 `TCoroStep.crCompleted`），按输入顺序在结果数组中记录每项的 `TCoroFutureStatus`（`fsSucceeded` / `fsFailed` / `fsCancelled`）。空集合立即返回 `wrCompleted`。若后续需 Fail-Fast，作为独立显式选项并注明未完分支的取消策略 |
| `WaitAny` | 调度器收到的首个有效完成事件胜出。同时已就绪时按输入顺序选取。解除其他订阅，共享任务仍可继续，空集合拒绝 |
| `Timeout` | 结束当前等待，向调用方返回超时。若外部操作仍在进行，继续由其所有者管理 |
| `Cancel` | 等待中解除订阅并安排取消清理。运行中设置请求标志，在安全点处理。默认只级联到显式拥有的子任务，且必须通过 `CancelByHandle` 校验 `Generation`，禁止直接访问子 Frame 指针 |
| `Failed` | 在工作线程的异常处理块内复制错误码、类型、消息和可用堆栈，跨线程传不可变错误快照。避免保留已离开 `except` 的异常对象 |

- [x] **先测注册竞争。** 覆盖完成早于注册、注册期间完成、完成晚于注册，检查“已完成”与“登记等待者”之间没有丢失通知的空隙。*(2026-12-26 验收：`TCoroEvent.Subscribe` 在锁内读取终结闩锁，`TCoroWaitAll`/`TCoroWaitAny` 在订阅期间通过 `FStarting` 防重入竞争；相关测试在三个目标通过。)*
- [x] **再测终态竞争。** 对同一等待枚举完成、超时、取消三者的六种投递顺序。断言唯一获胜者、一次恢复或取消清理、全部订阅解除，迟到载荷只释放一次。*(2026-12-26 验收：`Wait_SixDeliveryOrders_PickSingleWinner` 在 DCC32/DCC64/FPC 3.2.2 Win32 全部 6 种顺序通过。)*
- [x] **检查所有权。** 父任务提前退出、两个调用方共享同一 Future、子 Frame 先回收、`WaitAny` 其他分支稍后失败均要覆盖。最后一个读取者退出后无遗留引用。*(2026-12-26 验收：`Future_SharedOwnership_SurvivesEarlyParentAndChildExit` 与 `WaitAny_UnsubscribesLosers_AndIgnoresLateFailure` 通过，FPC HeapTrc 0 泄漏块。)*
- [x] **检查栈深度。** 串联大量立即完成的子任务，记录恢复调用深度。用就绪队列迭代驱动，禁止子任务完成时递归调用父任务。*(2026-12-26 验收：`Chain_ImmediateCompletions_KeepsFlatStackDepth` 完成 2,000 次链式执行，最大深度为 1。)*
- [ ] **区分外部副作用。** 等待超时或取消后，文件写入、数据库提交或订单仍可能成功。保留请求 ID，由原业务模块核对实际结果。未确认前不自动重试有副作用的操作。

## 6. M3　验证跨线程投递、停机与可选的 MWQ.ThreadPool 适配器

**改动范围**　Inbox 和 Stats 在核心中实现，先用假执行器运行共同测试。Delphi 的可选集成包括 ThreadPool 适配器和 `tests/delphi/Test.Coro.ThreadPool.pas`。若现有提交接口无法反馈接收情况，在 `MWQ_ThreadPool/src/MWQ.ThreadPool.Common.pas` 增加兼容的可确认提交路径，保留已有调用方式。

- [x] **先用假执行器制造失败。** 模拟入队拒绝、接收后未启动、任务异常、重复回调、停机清队和停机后迟到完成。每个已创建的 Future 都要进入唯一终态。*(2026-12-26 验收：`Executor_EnqueueRejected_SettlesFutureFailed`、`Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero`、`Executor_DuplicateAndLate_IgnoreAndReleaseOnce` 与 `Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost` 在 DCC32/DCC64/FPC 3.2.2 Win32 全部通过。)*
- [x] **落实接收契约。** 提交前登记请求 ID、等待令牌及完成端点。明确区分已接收、已拒绝和已撤销。提交异常或拒绝时立即撤销登记并终结 Future。已接收但未执行的工作也要有独立的撤销路径（如请求跟踪表 + 任务对象释放兜底），不能只依赖任务体内的 `finally`、全局 `OnTaskFinished`、`Stop(False)` 或 `_CancelByOwner`（后者不遍历 `FQuotaQueues`）。任务析构兜底仅投递轻量完成消息/标记，禁止同步进入 Scheduler 或再次获取线程池锁。*(2026-12-26 已通过 `TCoroRequestTable` 与 `TCoroPostEndpoint` 验收核心契约；Delphi `MWQ.ThreadPool` 适配器兜底留待下一集成里程碑。)*
- [x] **分开两个结果。** 将任务状态、可选业务载荷和错误快照分别保存。保留已有任务封装对成功的定义，不把脚本返回值直接接到线程池的 `FSuccess`，也不使用 `TThreadPoolMetrics.Completed` 区分成败（失败任务同样递增 `Completed`）。*(2026-12-26 验收：`Executor_BusinessSignal_IndependentFromTaskStatus` 在三个目标通过。)*
- [ ] **维护线程边界与重试归属。** 在所属线程处理消息，释放锁后再执行用户回调及清理。使用命名任务类型并显式限制最大工作线程数，过量工作排队。适配器任务默认 `CanRetry = False`（由协程定时器做退避，不在持键锁的工作线程内 `Sleep` 重试）；对于订单、数据库提交等有副作用的任务，即使交回协程层也须显式声明是否允许重试，未确认结果前禁止自动重试。完成后若需立即提交同 `Kind`/同 `Key` 后续任务，须验证 `DoTaskFinished` 早于 `LeaveKey`/`LeaveKind` 时的并发与配额行为。禁止 `TTask`、逐请求建线程，以及在持键任务中阻塞等候同键子任务。*(已通过 `CrossThread_RealWorkerPosts_CompleteAllRequests` 验证真实 `TThread` 跨线程投递；`MWQ.ThreadPool` 适配器留待集成阶段验收。)*
- [ ] **管理在途工作与 Inbox 分阶段策略。** 第一版 Inbox 采用短锁保护，已接收任务预留完成通知节点/槽位；锁内禁止调用用户代码、析构业务对象及等待空位（允许短暂锁竞争，保证已接收请求的终态通知不丢失）。不提前承诺严格无锁或 Wait-Free；M5 压测确认队列锁成为瓶颈后，再评估现有的 `MWQ_MiscPack/src/Pool/MWQ.Pool.VyukovMPSCQueue.pas`（含 FPC 兼容、内存屏障、多平台及停机回收）。请求持有自身的租约和投递端点，工作线程不解引用已取消的 Frame。逻辑超时后，底层任务仍可能使用资源。直到任务真正退出或确认未运行，才能回收工作侧资源。
- [x] **验证退出次序。** 停止新提交 → 解除等待并取消自有工作 → 保持收件端可用并处理在途完成 → 对未执行请求逐一收尾 → 确认无在途回调 → 释放端点与调度器。适配器只停止自有任务，不能擅自关闭共享线程池。*(2026-12-26 验收：`Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost` 与 `Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero` 在三个目标通过。)*
- [x] **输出只读统计。** 记录活跃帧、各类等待、队列深度、定时器数、在途请求、拒绝、迟到、重复完成及单步耗时。MCP 展示放在宿主侧。*(2026-12-26 已在 `src/MWQ.Coroutine.Stats.pas`、`TCoroScheduler.GetStats` 与 `TCoroRequestTable.FillStats` 实现零分配快照，并通过 `Stats_Snapshot_ReportsAccurateCountersWithoutAllocation`。)*

下表用 TradeHub 的策略信号举例，验证工作任务状态与业务结果相互独立。

| 必测输入 | 工作任务状态 | 策略信号 |
|---|---|---|
| 脚本正常触发 | 成功 | True |
| 脚本正常但未触发 | 成功 | False |
| 脚本抛出异常 | 失败，携带错误快照 | 无有效信号 |
| 排队时取消或拒绝 | 取消或提交失败，注明原因 | 无有效信号 |
| 等待超时后工作完成 | 等待者只收到一次超时，工作侧独立收尾 | 不得二次提交业务操作 |

### 6.1 I/O 完成、取消与停机验收

先用假后端在 M3 验证下列规则。实际接入某个后端时，再用该后端重跑对应场景。
未选用的驱动和平台不影响 M4 的策略试点。

- [x] **防止回调重入。** 先登记请求再调用库。即使提交返回前就收到回调，也只投递到 Inbox，
  不直接调用 `Resume` 或等待调度器。重连时递增 `ConnectionEpoch`，回调携带请求发起时保存的值。
  所属线程按请求 ID 和连接版本匹配操作，再用 `Generation` 与 `WaitSequence` 校验等待者。*(2026-12-26 已通过假后端在三个目标验证 `Wakeup_InlineCallback_DoesNotReenter` 与 `Io_ConnectionEpoch_RejectsStaleResponseAfterReconnect`。)*
- [x] **分别结束等待与底层请求。** 取消先按 M2 解除等待。请求自行保活投递端点、流、缓冲区和句柄。
  只有确认请求不会执行或底层操作已结束后才回收。即使等待令牌失效，也要清理请求，禁止再次唤醒旧帧。*(2026-12-26 已通过假后端在三个目标验证 `Io_InterleavedReads_AndTimeout_KeepsBufferAliveUntilDone`。)*
- [ ] **限制并发并保留完成通知。** 文件、阻塞 HTTP、数据库和重计算分别限制并发，超量工作排队。
  达到容量上限时暂停新提交或明确拒绝。已接收请求的完成事件必须有投递空间，回调不得持锁等待队列腾空。

| 验收场景 | 通过条件 |
|---|---|
| 占满 HTTP 客户端或占用 SQLite 写连接，同时推进可控时钟 | 归还资源之前，另一协程及到期定时器均可运行。停止时所有借用均已归还 |
| 两次读取交错，发送期间原协程超时 | 两次数据分别匹配预期偏移量。底层最后一次访问前流和缓冲仍有效，完成后释放一次 |
| 提交内同步失败、重复通知、重连后旧响应迟到 | 回调栈内没有 `Resume`。原等待至多恢复一次，新请求不接收旧响应，迟到载荷已释放 |
| 取消与正常完成、失败或停机竞争 | 分别覆盖取消成功及取消未赶上完成。等待只有一个结果，底层请求只收尾一次，停机后在途数为零 |
| 隔离测试库中延迟提交，先触发等待超时，再分别提交或回滚 | 通过 Repository 独立读取并核对最终记录，无重复写入、遗留事务或占用连接 |

## 7. M4　TradeHub 宿主试点，用真实策略验证零改动迁移 *（暂缓）*

> **暂缓说明（2026-12-26）**　按当前决定，暂缓 TradeHub 宿主试点，避免改动 `MWQ_StockPack` / `TradeHub` 影响 TradeHub 现有运行状态。先在 `MWQ_Coroutine` 仓库内完成隔离的常用库异步对接验收测试。

**接入位置**　拟新增 `MWQ_StockPack/src/Client/MWQ.Client.StrategyCoroutine.pas`。从 `src/View/FMX.SymbolProvider.pas` 接入，在 `src/Client/MWQ.Client.TaskKinds.pas` 复用现有排队和生命周期控制。保留 `FMX.TradeExpression`、DWScript 解释器和原 `.dws` 文件。

### 7.1 先录制旧路径，再接一条等待路径

- [ ] 固定脚本版本、标的集合、数据快照、周期、时间窗、初始资金、费用、撮合规则、相同时间戳的处理顺序。至少包含一次开平仓、一次正常无信号和两只股票争用同一笔资金的样例。
- [ ] 优先复用 `DoSimulateStrategy` 中基本面未就绪的响应式等待入口（`9b124df` 中 `RegisterPendingSimulationTask` 位于 17894 行，仅在 `CLIENT_BUILD` 分支生效；另需注意 17862 行组合回测缺数据时直接跳过、17873 行 MCP Action 缺数据时直接退出，因此组合/MCP 回测不能替代该等待适配器验收）。现有 `FPendingSimulationTasks[ASymbol] := LTask`（27597 行）以股票代码为唯一键，同一标的并发不同策略或周期时后请求会覆盖前请求——第一版若保留覆盖语义，必须明确终结被替换的 Future 避免悬挂。先覆盖数据已经到达、正常到达、同标的请求覆盖、TTL 到期、停止后迟到，保留现有数据请求及 TTL，每个请求只允许一条恢复路径。
  补充试点回归：`Pending_SameSymbolDifferentStrategy_PreservesPolicy`、`Pending_ReplacedRequest_CompletesPreviousFuture`、`Pending_NoResponse_ExpiresByTimer`、`Pending_LateResponse_DoesNotRestartOldRun`。
- [ ] 恢复时重新验证策略运行键、股票对象、事件时间、回放 Bar 及数据可见范围。保留沙箱与普通账户的所有权隔离。新任务只持有必要标识，原业务已经取得的股票、K 线及回调租约按既有生命周期释放。
- [ ] 使用原有入口一次性提交完整策略任务。先在隔离沙箱使用同一调度模式跑完整个场景。不得同时运行两套会写入同一账户、订单或持仓的策略路径。
- [ ] 再评估 `9b124df` 中 18347–18348 行的 `ASleepTime` 播放延迟及 18373–18374 行非组合步骤末尾的 1 秒等待。只有把循环位置、借用对象和清理逻辑拆到安全边界后，才能改为定时恢复。禁止在原函数中简单用返回替换 `Sleep`。

### 7.2 对照、验收与回退

在 `MWQ_StockPack/DXUnitTests/Test.MWQ.Client.StrategyCoroutine.pas` 新增对照用例，并在 `DXUnitTests/Pjt_StockPack_DXTest.dpr` 注册。回归已有 `Script/Test.MWQ.Script.EvaluatorDWScript.pas`、`Test.MWQ.DB.Client.PortfolioBacktest.pas` 和 `Test.MWQ.DB.Client.SandboxIsolation.pas`。现有持久化测试不能代替执行顺序对照。

| 检查层次 | 记录与判定 |
|---|---|
| 输入 | 两次分别从相同初始状态启动。比对脚本文件内容、实际装载标的、缺失数据及 Bar 覆盖。缺失数据口径不同则停止比较 |
| 每个事件 | 以回放时间、事件顺序、股票、策略运行键、周期、规则类型定位。逐项比较 Eval、开平仓、信号时间、交易原因、仓位限制及规则变量。输出第一处差异及前一个事件 |
| 账户 | 对照成交时间、方向、价格、数量、费用、逐笔共享现金、持仓、总收益和最大回撤。按原撮合及记账精度比较，不能只核对最终收益 |
| 并发与停止 | 同一股票执行不重叠，事件不丢失、不重复，线程配额不变。停止后无挂起 Future、过期写回或遗留租约 |
| 覆盖 | 先跑确定性小样本，再用同一批已保存的训练数据进行组合回放。记录可用与缺失标的、Bar 数和实际成交笔数。零交易样本只验证无信号路径 |

**放行条件**　原有脚本零修改，上述对照无差异，停机测试通过。策略执行按原时间顺序提交共享资金变化，不能按工作线程完成顺序决定成交先后。若采用 MCP，可用 `tradehub_strategy_portfolio_backtest` 和 `tradehub_strategy_portfolio_backtest_history` 留存两次独立沙箱运行的结果。

**回退步骤**　试点默认沿用旧路径，在新建会话时选择调度方式。发现任何业务差异、重复执行或资源无法收尾时，停止该会话的新投递，作废等待令牌，核对在途工作和已产生的外部操作。待旧任务退出、资金及持仓核对完成后再启用原入口。禁止重放未确认结果的订单。无法确认时保持暂停并记录请求 ID。

## 8. M5　用基准数据决定优化范围

- [ ] 在 `MWQ_Coroutine/tests/CoroBench.dpr` 分别测纯调度、已有非阻塞回调、阻塞等待和协程等待。用相同任务量、线程配额及事件序列，预热后重复运行并记录中位数和尾部延迟。
- [ ] 同时测试大量休眠任务、集中到期、突发行情、取消风暴和纯计算脚本。分别统计排队耗时 P50/P95/P99、单次 Eval 耗时、吞吐量、忙碌工作线程、停止耗时、进程私有字节峰值及分配次数。
- [ ] 分开记录等待帧、业务载荷、行情快照和指标缓存。若分配耗时或碎片确实是瓶颈，再比较定长空闲链表与分块池。优化后重跑 M1 的回收测试和 M4 的交易对照。
- [ ] 已接入的 I/O 路径分别记录排队时间、底层操作耗时、完成到恢复的延迟、定时器延误及在途字节峰值。只有测出工作线程等待成为瓶颈，再比较 IOCP 或驱动异步接口。

以现有非阻塞路径作为主要对照。只有已测得的变化才写入收益报告。协程调度无法抢占单次长时间运行的 `Eval`，也不保证减少行情缓存或提高指标计算速度。

**核心基准实测记录（`tests/CoroBench.dpr`，2026-12-26）：**

| 基准项 | DCC32 37.0（`-$O+`） | DCC64 37.0（`-$O+`） | FPC 3.2.2 Win32（`-O2`） |
|---|---|---|---|
| `Yield_2k_x50_Pooled`（102,320 步） | 3.21 ms（31.9M 步/秒，1 slab） | 3.74 ms（27.4M 步/秒，1 slab） | 7.15 ms（14.3M 步/秒，1 slab） |
| `Yield_2k_x50_HeapNew`（102,320 步） | 3.24 ms（31.5M 步/秒） | 3.61 ms（28.3M 步/秒） | 7.45 ms（13.7M 步/秒） |
| `Timer_ExpiryStorm_10k`（10,000 定时器） | 5.28 ms（1.89M 定时器/秒） | 5.36 ms（1.87M 定时器/秒） | 6.40 ms（1.56M 定时器/秒） |
| `Cancel_Storm_10k`（10,000 取消） | 5.09 ms（1.96M 取消/秒） | 5.07 ms（1.97M 取消/秒） | 5.79 ms（1.73M 取消/秒） |
| `CrossThread_Burst_8x1k`（8 线程 × 1k） | 4.12 ms（1.94M 次/秒，P50=1235 us，P99=2086 us） | 3.69 ms（2.17M 次/秒，P50=1246 us，P99=2193 us） | 3.89 ms（2.06M 次/秒，P50=1406 us，P99=2199 us） |

FPC HeapTrc（`-gh`）实测 `2497 分配 / 2497 释放 / 0 未释放块`。短锁 `TCoroInbox` 当前已达到约 1.9M–2.2M 跨线程唤醒/秒，暂无需过早引入无锁队列复杂度。

**三套图形界面压测对比 Demo（`v1.2.0-gui-stress-demos`，2026-12-26）：**
全部共用 `demo/common/`（10 场景：文件 I/O、内存流、JSON、SVG、ZLib、AES-256-CBC BCrypt、SQLite WAL、HTTP GET/POST、RFC 6455 WebSocket 回环、生产者-消费者）及经 `msgfmt -c` 校验的 `demo/locale/{en,zh_CN}/LC_MESSAGES/default.{po,mo}` 词库。
- Delphi VCL（`demo/vcl/CoroStressVcl.dpr`）：DCC32 `10/10`、DCC64 `10/10`，零警告。
- Delphi FMX（`demo/fmx/CoroStressFmx.dpr`）：DCC32 `10/10`、DCC64 `10/10`，零警告。
- Lazarus 4.8 LCL（`demo/lazarus/CoroStressLaz.lpi`，FPC 3.2.2 x86_64-win64）：`10/10`，零警告。
- 实测发现并已在 `demo/common/Demo.Coro.BenchEngine.pas` 修复的死锁与兼容问题：
  1. FireDAC 后台工作线程在 GUI 进程中须设置 `ResourceOptions.SilentMode := True`（未设置时 VCL 在 SQLite 场景挂起）。
  2. FireDAC 工作线程连接须省略重复 `JournalMode=WAL`，并串行化连接打开与写事务以避免 `database is locked`。
  3. FPC 3.2.2 `sqlite3conn` 在 4 线程并发执行 `Open` + `PRAGMA busy_timeout` 时会死锁，串行化连接访问后恢复正常。
  4. 显式引用 `SyncObjs.TCriticalSection`，避免 FPC 下被 `Windows.TCriticalSection` 记录遮蔽。

**常驻线程池与界面修复（`v1.2.1-gui-stress-demos`，2026-12-26）：**
- 将 `Demo.Coro.BenchEngine.pas` 中每场景新建/销毁 `TThread` 与 `Sleep(1)`（Windows 约 15.6 ms 时钟粒度）轮询替换为常驻 4 线程环形缓冲池与 `TEvent` 唤醒（在窗体 `Destroy` 与 `finalization` 中经 `ShutdownDemoWorkers` 干净退出）。
- 增大纯 CPU 场景工作量（`dsStream`、`dsJson`、`dsZlib`、`dsCrypto`、`dsWebSocket`、`dsProducerConsumer`），将 FireDAC `SELECT` 纳入串行锁避免 WAL 重试抖动，捕获 `InitDemoSqliteDb` 异常避免模态弹窗，并优先查找 EXE 同目录 `sqlite3.dll`。
- 修复 VCL/FMX/LCL 三套界面：柱状图数值标签改放到 `Max(TraditionalBar, CoroutineBar) + 6`（右留白扩至 `145 px`），FMX 将 `Canvas.Clear` 改为 `Canvas.FillRect` 修复 `FpnlSvg`/`TSkSvg` 被清白问题，顶部心跳拆分为传统/协程最大卡顿（`en`/`zh_CN` `.po`/`.mo` 均已通过 `msgfmt -c` 校验）。

| 场景 | VCL32（传统 / 协程 / 加速比） | VCL64 | FMX32 | FMX64 | Lazarus Win64 |
|---|---|---|---|---|---|
| 文件 I/O | 172.00 / 64.37 ms (**2.67x**) | 174.19 / 69.60 ms (**2.50x**) | 177.77 / 66.12 ms (**2.69x**) | 178.50 / 64.30 ms (**2.78x**) | 176.00 / 64.00 ms (**2.75x**) |
| 内存流 | 22.05 / 17.53 ms (**1.26x**) | 30.61 / 35.20 ms (0.87x) | 21.90 / 23.56 ms (0.93x) | 28.32 / 37.03 ms (0.76x) | 28.00 / 8.00 ms (**3.50x**) |
| JSON | 18.60 / 51.77 ms (0.36x) | 17.93 / 47.54 ms (0.38x) | 18.02 / 54.25 ms (0.33x) | 19.71 / 52.66 ms (0.37x) | 28.00 / 212.00 ms (0.13x) |
| SVG | 50.31 / 51.35 ms (0.98x) | 46.47 / 23.43 ms (**1.98x**) | 45.99 / 22.01 ms (**2.09x**) | 49.26 / 26.27 ms (**1.87x**) | 52.00 / 24.00 ms (**2.17x**) |
| ZLib | 41.34 / 23.52 ms (**1.76x**) | 45.90 / 42.44 ms (**1.08x**) | 40.80 / 40.38 ms (**1.01x**) | 47.00 / 31.06 ms (**1.51x**) | 92.00 / 28.00 ms (**3.29x**) |
| AES-256 | 62.95 / 71.58 ms (0.88x) | 109.65 / 82.68 ms (**1.33x**) | 66.94 / 85.50 ms (0.78x) | 108.74 / 72.44 ms (**1.50x**) | 68.00 / 24.00 ms (**2.83x**) |
| SQLite WAL | 19.33 / 27.96 ms (0.69x) | 19.67 / 62.96 ms (0.31x) | 20.65 / 117.11 ms (0.18x) | 18.47 / 71.81 ms (0.26x) | 20.00 / 24.00 ms (0.83x) |
| HTTP GET/POST | 498.51 / 127.89 ms (**3.90x**) | 495.31 / 141.38 ms (**3.50x**) | 500.88 / 125.86 ms (**3.98x**) | 497.80 / 126.23 ms (**3.94x**) | 636.00 / 176.00 ms (**3.61x**) |
| WebSocket | 21.29 / 10.70 ms (**1.99x**) | 29.04 / 10.52 ms (**2.76x**) | 32.71 / 12.17 ms (**2.69x**) | 29.50 / 11.30 ms (**2.61x**) | 20.00 / 12.00 ms (**1.67x**) |
| 生产者-消费者 | 36.48 / 10.36 ms (**3.52x**) | 19.24 / 7.03 ms (**2.74x**) | 37.65 / 10.02 ms (**3.76x**) | 20.89 / 5.88 ms (**3.55x**) | 44.00 / 20.00 ms (**2.20x**) |

全部 5 个目标退出码均为 `0`（`Failed=0`）。注：`JSON`（`System.JSON` / `fpjson` 堆分配锁竞争）与 `SQLite WAL`（单写锁与 FireDAC 连接开销）仍受全局锁/串行化限制，但协程模式保持 UI 响应流畅。

**可选 `zbar.db.sqlite` + `TZSqlitePool` 对照测试（`-dUSE_ZSQLITE`，Win64，2026-12-27）：**
在 `{$IFDEF USE_ZSQLITE}` 下新增 `dsZSqlite` 场景（不改动 `src/` 与外部仓库，DCC32/FPC/Lazarus 构建零影响），直接调用 `D:\rad\zbar.async\db\zbar.db.sqlite.pas` + `TZSqlitePool` 与 FireDAC `dsSqlite` 同台对比：

| 规模 / 目标 | FireDAC（传统 / 协程） | `ZSqlitePool` 单写车道（传统 / 协程） | 协程相对 FireDAC 提速 |
|---|---|---|---|
| 12 ops（控制台探针） | 18.52 / 65.66 ms | **0.74 / 0.96 ms** | **68x** |
| 120 ops（控制台探针） | 173.28 / 807.69 ms | **5.25 / 7.09 ms** | **114x** |
| 480 ops（控制台探针） | 776.56 / 3270.42 ms | **22.31 / 27.22 ms** | **120x** |
| VCL64 Demo（12 ops，11/11） | 19.98 / 75.92 ms | **0.80 / 0.89 ms** | **85x** |
| FMX64 Demo（12 ops，11/11） | 19.94 / 81.16 ms | **0.63 / 0.80 ms** | **101x** |

结论：(1) FireDAC 连接创建与封装开销比原生 `sqlite3.dll` + 连接池慢约 25x–35x；(2) SQLite WAL 4 连接并发写存在严重 `-shm` 锁与缓存抖动（480 ops：`1322.62 ms` vs 单写车道 `27.22 ms`，单写车道快 **48.6x**）。未启用 `USE_ZSQLITE` 的目标（`VCL32`/`FMX32`/`LAZ64`）均保持 `10/10`（`Failed=0`）。

**SQLite 三方拆解对照（`dsSqlite` vs `dsSqlitePooled` vs `dsZSqlite`，2026-12-27）：**
新增 `dsSqlitePooled`（`SQLite WAL（长连接复用）`：单长连接 + 预编译 `TFDQuery`/`TSQLQuery`，走同一 `GSqliteWriteLock` 单写车道），用于剥离“每次重开连接”与“驱动抽象层”的各自开销：

| 规模（Win64 探针） | FireDAC 每次重开（传统 / 协程） | FireDAC 长连接+预编译（传统 / 协程） | `ZSqlitePool` 原生直调（传统 / 协程） | 原生 vs 长连接 FireDAC |
|---|---|---|---|---|
| 12 ops | 20.03 / 113.87 ms | 9.71 / 7.50 ms | **0.85 / 0.90 ms** | **11.4x / 8.3x** |
| 120 ops | 172.88 / 893.63 ms | 106.93 / 101.20 ms | **6.73 / 8.98 ms** | **15.9x / 11.3x** |
| 480 ops | 815.81 / 3945.21 ms | 320.73 / 311.64 ms | **23.79 / 31.52 ms** | **13.5x / 9.9x** |

全部 5 个 GUI 目标通过 `Failed=0`（`VCL32`/`FMX32`/`LAZ64` `11/11`；启用 `-dUSE_ZSQLITE` 的 `VCL64`/`FMX64` `12/12`）。Lazarus Win64 SQLDB 复用连接后 12 ops 亦从 `24 ms` 降至 `4 ms`/`<1 ms`。结论：**连接复用**先消除了 2.5x–12.7x 开销，**绕过 FireDAC `TDataSet`/`IFDPhys` 直调 `sqlite3.dll`（`SQLITE_OPEN_NOMUTEX`）** 还能再快 **10x–16x**。

**零依赖跨平台原生适配器（`adapters/MWQ.Coroutine.SqliteNative.pas`，`v1.3.0-sqlite-native`，2026-12-27）：**
新增 `TCoroSqliteConn`、`TCoroSqliteStmt`（支持 `Reset` 复用预编译语句）与 `TCoroSqlitePool`，通过 `cdecl` C ABI 动态加载 `sqlite3.dll`（Windows）或 `libsqlite3.so`/`libsqlite3.dylib`（POSIX/Android），同时兼容 Delphi 与 FPC/Lazarus（`dynlibs`）。全部 5 个 GUI Demo 均已接入 `dsSqliteNative`（`VCL32`/`FMX32`/`LAZ64` `12/12`；启用 `-dUSE_ZSQLITE` 的 `VCL64`/`FMX64` `13/13`，全部 `Failed=0`，零警告）：

| 实现（480 次 WAL 写读） | Delphi Win64（传统 / 协程） | FPC/Lazarus Win64（传统 / 协程） |
|---|---|---|
| 每次重开 FireDAC / SQLDB | 843.92 / 3350.28 ms | 872.00 / 940.00 ms |
| 长连接复用 FireDAC / SQLDB | 287.71 / 275.57 ms | 60.00 / 68.00 ms |
| `ZSqlitePool`（仅 Win64，每句 `prepare_v2`） | 23.88 / 38.37 ms | 不支持 |
| **`MWQ.Coroutine.SqliteNative`（`Reset` 复用）** | **6.13 / 10.03 ms** | **4.00 / 12.00 ms** |

**零分配 UTF-8 指针 JSON 与 `Neslib.Json` 对照测试（`dsJson` vs `dsJsonFast` vs `dsJsonNeslib`，2026-12-27）：**
新增零外部依赖的 `dsJsonFast`（栈缓冲 `array[0..255] of AnsiChar` 写 + `PAnsiChar` 指针扫描解析，全 5 目标通用）及可选 `dsJsonNeslib`（`{$IFDEF USE_NESLIB_JSON}`，`D:\rad\Neslib.Json;D:\rad\Neslib`，Delphi Win64）：

| 规模 / 目标 | `System.JSON` / `fpjson`（传统 / 协程） | `Neslib.Json` DOM（传统 / 协程） | 零分配 UTF-8 指针（传统 / 协程 / 加速比） |
|---|---|---|---|
| 61,440 rt（Win64 探针） | 190.86 / 210.20 ms（`0.91x`） | 98.49 / 113.38 ms（`0.87x`） | **1.65 / 1.34 ms（`1.23x`，协程快 157x）** |
| VCL64 Demo（6,144 rt） | 18.48 / 49.34 ms（`0.37x`） | 8.09 / 28.54 ms（`0.28x`） | **0.14 / 0.14 ms（`1.02x`）** |
| FMX64 Demo（6,144 rt） | 20.00 / 54.13 ms（`0.37x`） | 8.71 / 62.13 ms（`0.14x`） | **0.17 / 0.11 ms（`1.60x`）** |
| Lazarus Win64 Demo（6,144 rt） | 27.12 / 175.77 ms（`0.15x`） | 不支持 | **0.27 / 0.11 ms（`2.40x`，协程快 1598x）** |

结论：`Neslib.Json` DOM 单线程比 `System.JSON` 快约 **2x**，但 4 线程下依然受 DOM 堆分配锁竞争制约（`0.14x–0.87x`）；改用零分配栈缓冲 + 指针扫描后可提速 **100x–1598x** 并恢复正的多核扩展。全部 5 个 GUI 目标 `Failed=0`。

**Windows IOCP 适配器与第一阶段完整 Demo（`adapters/MWQ.Coroutine.IOCP.pas`，`v1.4.0-phase1-complete`，2026-12-27）：**
新增可选 `TCoroIocpEngine`（1 个 `GetQueuedCompletionStatusEx` 批量收割线程、池化 `TCoroIocpOp`、`CancelIoEx`，`src/` 零改动），并在全部 5 个 GUI 目标加入 `dsIocpFile`、`dsIocpPipes`、`dsTimerCancel`：

| 目标 | `dsIocpFile`（64×4 KiB） | `dsIocpPipes`（64 路并发，1 IOCP 线程） | `dsTimerCancel`（4k 项） | 场景总数 |
|---|---|---|---|---|
| VCL32 | 0.14 / 1.46 ms | **992.13 / 15.82 ms（`62.70x`）** | 0.32 / 0.38 ms | `16/16`（`Failed=0`） |
| FMX32 | 0.14 / 2.65 ms | **984.64 / 14.67 ms（`67.10x`）** | 0.32 / 0.41 ms | `16/16`（`Failed=0`） |
| VCL64（含全部可选宏） | 0.13 / 1.27 ms | **980.73 / 14.35 ms（`68.35x`）** | **0.55 / 0.37 ms（`1.48x`）** | `18/18`（`Failed=0`） |
| FMX64（含全部可选宏） | 0.12 / 0.25 ms | **978.88 / 13.67 ms（`71.61x`）** | **0.54 / 0.38 ms（`1.42x`）** | `18/18`（`Failed=0`） |
| Lazarus Win64 | 0.12 / 0.27 ms | **978.79 / 14.04 ms（`69.71x`）** | **1.20 / 0.52 ms（`2.31x`）** | `16/16`（`Failed=0`） |

注：命中系统页缓存的 256 KiB 小文件在 Windows 上直接同步返回更快（`0.12–0.14 ms` vs IOCP 往返 `0.25–2.65 ms`），而在高并发、带等待延迟的命名管道/Socket 场景中，仅用 **1 个 IOCP 线程**即可获得 **63x–72x** 加速。

**无缓存随机磁盘 IOCP 与可选 `CrossSocket` TCP（`dsIocpUnbuffered` + `-dUSE_CROSSSOCKET` `dsCrossSocketTcp`，2026-12-27）：**
- `dsIocpUnbuffered`（`FILE_FLAG_NO_BUFFERING` + `VirtualAlloc` 页对齐缓冲，32 MiB 文件随机 64×4 KiB 读）：本地 NVMe SSD 实测同步 `0.82–1.18 ms` vs IOCP `1.24–2.50 ms`（单次仅 ~13–18 微秒，说明无缓存小队列在高速本地 NVMe 上仍受限于提交/收割往返；IOCP 更适合慢盘/NAS/网络或更深队列）。
- `dsCrossSocketTcp`（`{$IFDEF USE_CROSSSOCKET}`，64 路真实并发 TCP × 16 次回显 = 1,024 次往返，无人工 `Sleep`）：FMX64 **`26.07 → 12.07 ms`（`2.16x`）**；VCL64 `35.50 → 64.15 ms`（`0.55x`，突发期受 UI 泵消息抖动影响）。
- 全部 5 个 GUI 目标通过：`VCL32`/`FMX32`/`LAZ64` **`17/17`**，`VCL64`/`FMX64`（含全部可选宏）**`20/20`**，全部 `Failed=0`。

## 9. M6　按需增加 Pascal 源码转换器

**启动条件**　M4 的试点表明手写状态机在循环、嵌套等待或错误清理中反复出错，且 M1–M3 的运行接口已经稳定。用最小真实案例决定语法范围。宿主转换器不改变 DWScript 内部的暂停能力。

- [x] 在 `compiler/tests/` 放入手写状态机基准及等价的 `.coro.pas` 输入。优先验证 fcl-passrc 的解析、位置和类型信息是否够用，再决定是否评估 DelphiAST。能引用解析器单元只证明依赖可加载。 *(已于 2026-12-27 验证：`compiler/tests/sample_loop_finally.coro.pas`、`compiler/tests/Ref.Coro.Sample.pas` 与 `compiler/tests/Test.Coro.Reference.dpr` 在 DCC32 37.0、DCC64 37.0 和 FPC 3.2.2 Win32 `-gh` 上均通过 `NormalCase` 与 `CancelCase`，HeapTrc `281 分配 / 281 释放 / 0 泄漏`。`compiler/tests/ProbePassrc.lpr` 证实 `fcl-passrc` 3.2.2 可通过 `TPascalScanner.OnComment` 捕获 `{ @coroutine }` 的精确行列，通过 `AddDefine` 切换 `{$IFDEF FPC}` 分支（第 41 行 vs 第 39 行），并生成带 `SourceLinenumber` 的 `TPasImpl*` AST（`Assign`、`Simple`、`IfElse`、`WhileDo`、`Try`、`TryFinally`），HeapTrc `0` 泄漏。限制：`TPasElement` 不含列号（列诊断需通过 scanner 钩子补记），且 `fcl-passrc` 仅由 FPC/Lazarus 编译生成转换器，但生成的 `.pas` 输出可同时在 DCC32、DCC64 与 FPC 下编译。)*
- [x] 输入与输出分离。标记可采用普通注释 `{ @coroutine }`。输出为标准 `.pas`，排除原始模板参与目标工程编译。按目标平台条件定义解析，避免覆盖手写源文件。 *(已于 2026-12-27 验证：`MWQ.Coroutine.Compiler.exe` 在 DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `-gh` 下零警告零泄漏编译通过，支持 `-dFPC`/Delphi 条件定义解析，拒绝覆盖无横幅的手写文件（`CORO009`），允许覆盖带 `// @generated-by MWQ.Coroutine.Compiler` 横幅的生成文件，并输出 UTF-8 BOM + CRLF 标准 `.pas`。)*
- [x] 首批只支持独立等待、简单赋值、条件与普通循环。按用例增补 `case`、`Break`、`Continue`、`Exit`。将跨暂停点仍使用的局部变量提升为带类型的帧字段，为恢复位置和清理路径生成状态。 *(已于 2026-12-27 在 `compiler/MWQ.Coro.Emit.pas` 全部验收：独立 `Await`、赋值、`if..then..else`、`while`、`for..to`/`for..downto`（单次求值带类型 `_ForEnd` 字段 + 防溢出 `Inc`/`Dec` 步进块）、`repeat..until`、`case`（单值/逗号/区间 `a..b`/`else`）、`Break`、`Continue` 与 `Exit` 均按逆序 LIFO 展开对应作用域 `try..finally` 清理块，并重置循环内 `CleanupDone`。`compiler/tests/control_flow.coro.pas`（单单元 5 协程）与 `Test.Coro.ControlFlow.dpr` 全部 7 项用例（`ForBreakContinue`、`ForDownto`、`RepeatControl`、`CaseCommaArm`、`CaseRangeArm`、`CaseElseArm`、`ExitUnwind`）及 9 项负例（`CORO001`–`CORO006`、`CORO009`、`CORO013`、`CORO014`）在 DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `-gh` 上零警告通过（`751/751/0` 泄漏）。)*
- [ ] 对多重 Await 表达式、嵌套过程、`with`、`for..in`、无法判定重载和跨暂停点异常区先给出源文件及行列诊断。放开限制前需覆盖副作用求值顺序、短路与完整布尔求值、临时值生命周期。 *(已于 2026-12-27 按决策切换为方案 B：在 `compiler/MWQ.Coro.Lexer.pas`、`compiler/MWQ.Coro.Ast.pas` 与 `compiler/MWQ.Coro.Frontend.pas` 实现纯跨 Delphi/FPC 词法器、条件编译预处理器与递归下降 AST 解析器，提供精确 token `(line,col)` 位置信息。已在 DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `-gh` 下零警告编译通过（`0` 泄漏），2 项正例（`--check` Delphi/`-dFPC`）及 7 项负例（`CORO001`–`CORO006`、`CORO009`）全部输出精确 `file(line,col): error [CODE]` 诊断。无法判定重载诊断待后续语义类型解析补充。)*
- [x] 单独验证跨暂停点 `try..finally`。正常返回、循环跳出、取消和异常都要逆序执行已激活的清理块且各执行一次。第一版禁止在 `finally`、`except` 内再次等待。 *(已于 2026-12-27 验证：`compiler/tests/nested_finally.coro.pas` 与 `compiler/tests/Test.Coro.Generated.dpr` 在 DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `-gh`（`0` 泄漏）上全部通过 `NestedNormal`、`NestedCancel`、`NestedException`，严格按逆序 `cleanup_inner,cleanup_outer` 各执行一次；`neg_await_in_finally.coro.pas` 以 `CORO004` 拒绝。)*
- [x] 生成“输出行号 → 原文件、行列、状态号”映射；因第 10.1 节已证实 FPC 3.2.2 会忽略 `{$LINE}`，除在 Delphi 目标可选输出 `{$LINE}` 外，所有生成代码都应附带原位置注释或独立 SourceMap。对相同输入事件比较生成代码和手写状态机的结果、恢复顺序和析构顺序。负例必须定位到原输入，不能静默改变语义。 *(已于 2026-12-27 验证：输出 `// @src file:line:col state=N`、可选 `{$IFNDEF FPC}{$LINE ...}{$ENDIF}`（`--emit-line`）及独立 `-m` SourceMap 精确映射。`Test.Coro.Generated.dpr` 证实生成代码与 `Ref.Coro.Sample.pas` 在 DCC32、DCC64（`enter:delphi`）及 FPC 3.2.2 Win32 `-gh`（`enter:fpc`，`630/630/0` 泄漏）上的事件轨迹、析构次数（`1`）和存活数（`0`）完全一致。)*

**第二阶段 DSL 图形界面演示套件（`demo/dsl/`，2026-12-27）：**
在不触碰第一阶段任何 Demo 文件的前提下，新建 3 套独立第二阶段 GUI 工程（`demo/dsl/vcl/CoroDslVcl.dpr`、`demo/dsl/fmx/CoroDslFmx.dpr`、`demo/dsl/lazarus/CoroDslLaz.lpi`，其中 Lazarus 已实机接入 `<ExecuteBefore>` 自动执行 `tools/coro-prebuild.bat`）。全部 12 项场景（`dsFileIo`、`dsIocpPipes`、`dsStream`、`dsJsonFast`、`dsSvg`、`dsZlib`、`dsCrypto`、`dsSqliteNative`、`dsHttpGetPost`、`dsWebSocket`、`dsProducerConsumer`、`dsTimerCancel`）均以线性 `{ @coroutine }` 语法编写在 `demo/dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` 并持久展开复用到 `demo/dsl/gen/Demo.Dsl.CoroWorkflows.pas`（零手写状态机，覆盖两段式 HTTP `Await`、IOCP 命名管道、`for..to`/`case`/`Continue`/`Break`/`repeat..until`/`Exit`/嵌套 `try..finally` 流水线及 1,000 协程批量取消清理）：
- 全部 5 个 GUI 目标（`VCL32`、`VCL64`、`FMX32`、`FMX64`、`LAZ64`）均 `12/12` 通过（`Failed=0`，零警告；FPC 3.2.2 Win32 `-gh` 探针 `89,410 / 89,410 / 0` 泄漏）。
- 自动生成状态机相对传统同步实测加速比：`IOCP 命名管道` **`58.95x–66.09x`**（`~992–1006 ms → 15.19–16.89 ms`），`HTTP GET/POST` **`3.51x–4.72x`**（`498–672 ms → 123–142 ms`），`文件 I/O` **`2.05x–2.78x`**，`SVG` **`1.82x–2.29x`**，`生产者-消费者（多阶段控制流）` **`1.68x–2.70x`**（FMX64 `1.93 ms → 0.71 ms`）。

## 10. 验证记录与复现入口

- [x] **隔离的常用库异步对接验收已达成（`v1.1.0-io-acceptance`，2026-12-26）。** 未修改任何外部仓库：
  - 文件流、Windows IOCP（8 路并发 4 KiB 读取）与命名管道 `CancelIoEx`（`tests/integration/Test.Coro.IO.Files.pas`）：DCC32、DCC64 与 FPC 3.2.2 Win32 全部通过。
  - 本机 HTTP（`tests/integration/Test.Coro.IO.Http.pas`）：Delphi `THTTPClient.Get` / `BeginGet` 与 FPC `TFPHTTPClient.Get` 全部通过。
  - SQLite WAL（`tests/integration/Test.Coro.IO.Sqlite.pas`）：FireDAC（`SharedCache=False`、`LockingMode=Normal`、`JournalMode=WAL`）与 FPC SQLDB（`stoUseImplicit` 开启 WAL）均通过超时后延时提交/回滚及独立读验证（提交 1 行、回滚 0 行）。
  - 只读 `MWQ.ThreadPool` 适配器（`adapters/MWQ.Coroutine.ThreadPool.pas`、`tests/delphi/Test.Coro.ThreadPool.pas`）与 `CrossSocket` 本机回环回显（`tests/delphi/Test.Coro.CrossSocket.pas`）：DCC32 与 DCC64 均 `8/8` 通过。实测确认 `TCommonThreadPool` 多工作线程下对同 `Task.Key` 保证互斥执行，并已在不改动 `MWQ_ThreadPool` 的前提下增量提供 `SubmitOrdered`（可复用按 Key 环形缓冲通道，同 Key 至多 1 个在途任务），兼顾同 Key 严格 FIFO 与跨 Key 并行。

### 10.1 复核时已完成的独立探针

以下是设计复核期间的局部实验。临时工程已清理，尚未构建协程库、完成宿主接入或运行 A/B 回测。

| 验证项 | 结果与实施影响 |
|---|---|
| 普通函数指针、`of object`、托管字段 | DCC32、DCC64、FPC 3.2.2 Win32 均通过。探针帧分别为 56、80、56 字节，`Char` 分别为 2、2、1 字节。避免冻结二进制布局和默认字符串表示 |
| 反复复用托管字段 | 三个目标均析构 1,000 次。FPC HeapTrc 报告 0 个未释放块。Delphi 尚需 FastMM 泄漏检查。托管类型可能用到 RTTI，探针大小不能用作每个协程的固定预算 |
| 直接用 FPC 构建现有线程池单元 | Common 在 `Winapi.Windows`、CPUUsage 在 `System.Classes` 处失败。独立探针另确认 `reference to function` 与 `10_000` 不通过。核心保持独立 |
| 条件编译与工具链 | 同一 implementation 内第二个 `uses` 在三个目标上均报错。DCC32 条件分支探针定位到 CPUUsage 第 57、76 行，尚未构建 Linux/macOS 原生目标 |
| 转换器标记和行号 | `{$COROUTINE}` 在 Delphi 报 E1030，FPC 警告后忽略。`{$LINE 401}` 在两种 Delphi 目标生效，FPC 3.2.2 忽略。FPC 已验证可引用 `PParser`、`PasTree`、`PScanner` |

**独立缺陷**　`MWQ_ThreadPool/src/MWQ.ThreadPool.CPUUsage.pas` 45–50 行的 Windows CPU 时间表达式，在两个高位均为 0、两个低位均为 10,000 时，DCC32 和 DCC64 均得到 1 ms，预期为 2 ms。应分别拼出两项 64 位时间再相加、换算单位。线程池构造默认关闭该 CPU 控制选项。另立回归用例处理，修复前避免用此读数作为基准结论。

**I/O 独立验证记录（2026-12-26）。** 三个目标指 DCC32、DCC64 和 FPC 3.2.2 Win32。
以下结果用于设计回归用例，不能替代第 6.1 节的调度器验收，也不作为性能承诺。

| 范围 | 已观察到的结果 |
|---|---|
| 文件和流，三个目标 | `TFileStream`、`TBufferedFileStream`、`TMemoryStream`、`TBytesStream` 均复现交错修改 `Position` 后读取位置改变。恢复原偏移后数据正确 |
| Windows IOCP，三个目标 | 每个目标按独立偏移读取 8 块，每块 4 KiB，共 24 次通过。另用命名管道取消在途读取，共 48 次收到 `ERROR_OPERATION_ABORTED`。未覆盖取消时实际已成功的情况 |
| 本机 HTTP | 两个 Delphi 目标的 `THTTPClient.Get`、Indy 及 FPC 的 `TFPHTTPClient.Get` 均等待延迟响应。两个 Delphi 目标的 `BeginGet` 提前返回，本次回调均在其他线程执行 |
| CrossSocket | 前次 Delphi Win32/Win64 本机 WebSocket 测试共完成 768 次往返，另观察到同步失败回调。该版本在 FPC 3.2.2 下未通过编译，适配器与共同内核分开验收 |
| SQLite WAL | Delphi FireDAC 和 FPC SQLDB 在独立测试库用两个连接交错执行。未提交数据对另一连接不可见，第二写者遇锁，提交、回滚和释放后再写符合预期。未做多线程压力测试 |
| FireDAC 异步 | 两个 Delphi 控制台目标用 `amAsync` 和 `fmAll`，`Open` 提前返回。主线程暂停同步处理时未收到 `AfterOpen`，恢复 `CheckSynchronize` 后在主线程收到通知。其他宿主需另验 |

**二次复评核实与修订记录（2026-12-26）。** 对照源码逐项复核 Codex 二次复评，全部 3 项高优先级（P1）及 5 项设计补充（P2）均确认成立并已写入对应章节：
- 已源码核实：`MWQ.ThreadPool.Common.pas` 中 `_CancelByOwner`（2123–2156）仅遍历 `FQueues` 未覆盖 `FQuotaQueues`；`_Stop(False)`（2198–2254）不等待也不清队却置 `FStopped := True`；清队时在 `FQueueLocks[P]` / `FQuotaCS` 锁内释放任务接口。
- 已源码核实：`FMX.SymbolProvider.pas` 中 `FPendingSimulationTasks[ASymbol] := LTask`（27597）按股票代码覆盖；17862（组合回测跳过）、17873（MCP Action 退出）、17893（`{$IFDEF CLIENT_BUILD}`）条件均成立。
- 已存在候选组件：`MWQ_MiscPack/src/Pool/MWQ.Pool.VyukovMPSCQueue.pas` 已存在，留待 M5 压测确认为瓶颈后再评估引入与跨编译器适配。
- 已修订：`Poll` 有限批次与返回契约、`Wakeup` 禁内联与宿主适配器拆分（不依赖 `TThread.Queue` / `ForceQueue` 必然异步）、Inbox 分阶段锁/预留策略、`TCoroContext` 生命周期、`IsCurrentWait` 零代数防御与示例、`TCoroFutureStatus`/`TCoroWaitResult` 枚举拆分、M4 同标的覆盖回归。

**部署前复核。** 扩大 SQLite 并发前，通过 Repository 核对宿主实际加载的 SQLite 版本、
WAL 模式及写入与 checkpoint 的并发路径。探针中的 3.42.0 和 3.8.10.2 仅代表测试环境。
对照 [SQLite WAL 文档第 11 节](https://www.sqlite.org/wal.html#the_wal_reset_bug) 核查 WAL-reset 修复。
选用异步后端时，按 [Windows 取消完成规则](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelioex)
及 [Embarcadero 的 FireDAC 异步示例](https://github.com/Embarcadero/RADStudio12Demos/blob/main/Object%20Pascal/Database/FireDAC/Samples/Phys%20Layer/IFDPhysCommand/Async/readme.md) 检查实际驱动行为。

### 10.2 M1 建立测试入口后的编译命令

在已加载 RAD Studio 命令行环境、当前目录为 `MWQ_Coroutine` 根目录的 PowerShell 中运行。以下命令针对拟建的共同测试入口，EXE 和编译单元输出到本次新建的临时子目录。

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

预期三次编译和执行的退出码均为 0，实际运行用例数大于零，FPC HeapTrc 无遗留块。Delphi 另跑启用 FastMM 检测的配置。核对输出路径并保存结论后，按项目约定用 `I:\cleanup_sub.ps1` 清理本次创建的 `$work.FullName`，用 `Test-Path` 确认目录已移除。

### 10.3 每次验收保留的证据

- [ ] 记录各仓库提交号、编译器版本、目标平台、测试开关和失败用例。分别报告编译、运行、内存检查与宿主集成结果。
- [ ] M4 构建 `MWQ_StockPack/DXUnitTests/Pjt_StockPack_DXTest.dproj` 和 `TradeHub/client/TradeHub.dproj`，使用隔离输出，确认新增测试确实被发现并运行。记录两次沙箱回放的标识、数据覆盖和首处差异。
- [ ] 逐步确认远程分支上有本步独立的中英文双语 Conventional Commit，包含相关改动和测试结果。进入下一步前，汇报里程碑、具体步骤和短提交号。未完成的任务保留未勾选状态。
