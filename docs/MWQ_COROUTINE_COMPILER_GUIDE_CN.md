# MWQ.Coroutine 源码转换器使用指南（M6）

[英文主文档](MWQ_COROUTINE_COMPILER_GUIDE.md)

`MWQ.Coroutine.Compiler` 是一个独立、零外部依赖的 Object Pascal 源码到源码转换器，将线性编写的 `{ @coroutine }` 模板文件（`*.coro.pas`）编译为标准 `.pas` 状态机单元，直接对接第一阶段 `MWQ_Coroutine` 运行时。转换器本体和生成的 `.pas` 代码均可在 Delphi（DCC32/DCC64）与 Free Pascal / Lazarus（FPC 3.2.2+）上通用编译。

---

## 1. 编译转换器

在 `MWQ_Coroutine` 仓库根目录执行（输出定向到隔离目录）：

```powershell
# Delphi Win32
dcc32 -B -NSSystem -Ucompiler -N0out\dcc32 -Eout\dcc32 compiler\MWQ.Coroutine.Compiler.dpr

# Delphi Win64
dcc64 -B -NSSystem -Ucompiler -N0out\dcc64 -Eout\dcc64 compiler\MWQ.Coroutine.Compiler.dpr

# Free Pascal 3.2.2 (Win32)
fpc -B -Mdelphi -Fucompiler -FUout\fpc -FEout\fpc compiler\MWQ.Coroutine.Compiler.dpr
```

---

## 2. 命令行参数说明

```text
MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line]
```

| 参数 | 必填 | 说明 |
|---|---|---|
| `-i <file>` | 是 | 输入的 `.coro.pas` 模板文件。不要将 `.coro.pas` 直接加入目标工程编译。 |
| `-o <file>` | 否 | 输出的标准 `.pas` 单元路径，不能与 `-i` 相同。输出固定为 **UTF-8 with BOM + CRLF**。 |
| `-m <file>` | 否 | 可选 SourceMap 路径，记录 `<输出行号> -> <源文件>:<行>:<列> state=<状态号>`。 |
| `-d<NAME>` | 否 | 可重复传入的条件编译符号（如 `-dFPC`、`-dWIN64`、`-dDEBUG`），用于控制 `{$IFDEF}` / `{$IFNDEF}` / `{$ELSE}` / `{$ENDIF}`。 |
| `--check` | 否 | 仅解析与校验，不写入输出文件。 |
| `--emit-line` | 否 | 在降级语句前输出 `{$IFNDEF FPC}{$LINE <line> "<file>"}{$ENDIF}` 供 Delphi 调试器映射源码行号（FPC 3.2.2 会忽略 `{$LINE}`）。 |
| `-h`, `--help` | 否 | 打印用法并以退出码 `0` 退出。 |

**退出码：** `0` = 成功，`1` = 语法/校验/防覆盖错误，`2` = 命令行参数错误。

**防覆盖保护：** 所有生成的 `.pas` 首行固定包含横幅：

```pascal
// @generated-by MWQ.Coroutine.Compiler
```

当 `-o <file>` 已存在但**不含**该横幅时，转换器会拒绝覆盖手写文件并报错 `CORO009`。

---

## 3. 编写 `.coro.pas` 模板

### 3.1 标记协程与调度器解析

在每个协程过程的 `interface` 声明与 `implementation` 实现上方 3 行以内放置普通注释 `{ @coroutine }`：

```pascal
unit Demo.MyTask;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TMyTaskInput = record
    Scheduler: TCoroScheduler;
    Step1: TCoroFuture;
    Step2: TCoroFuture;
  end;

{ @coroutine }
procedure RunMyTask(const AInput: TMyTaskInput);

implementation

{ @coroutine }
procedure RunMyTask(const AInput: TMyTaskInput);
var
  I: Integer;
begin
  try
    for I := 1 to 3 do
    begin
      Await(AInput.Step1);
      if I = 2 then
        Continue;
      Await(AInput.Step2);
    end;
  finally
    // Cleanup executes once in LIFO order on normal exit, Break, Continue, Exit, cancel, or exception.
  end;
end;

end.
```

**调度器定位规则：** 转换器按以下顺序自动解析 `TCoroScheduler` 表达式：
1. 第一个类型为 `TCoroScheduler` 的参数；或
2. `<首参数>.Scheduler` 字段（例如 `AInput.Scheduler`）。

两者均无法定位时报错 `CORO012`。

### 3.2 支持的语法子集

| 语法结构 | 支持 | 说明 |
|---|---|---|
| 独立 `Await(futureExpr);` | 支持 | 在 `TCoroFuture` 上挂起并注册 `TCoroWaitToken`，恢复/取消/析构时自动退订。 |
| 赋值（`:=`、`+=`、`-=`、`*=`、`/=`） | 支持 | 参数与局部变量自动提升为 `T<Name>Frame` 带类型字段。 |
| `if..then..else` | 支持 | 含 `Await`/`Exit`/循环跳转时降级为状态分支，否则保持内联。 |
| `while..do` | 支持 | 完整支持 `Await`、`Break`、`Continue`、`Exit`。 |
| `for..to` / `for..downto` | 支持 | 入循环单次求值终值至带类型 `_ForEnd_<N>` 字段；步进块先比较后 `Inc`/`Dec` 防边界溢出。 |
| `repeat..until` | 支持 | `Continue` 跳转至 `until` 条件块，`Break` 跳出至循环后。 |
| `case..of`（单值、逗号、`a..b` 区间、`else`） | 支持 | 原生 `case` 状态分发，兼容任意枚举/有序类型且无需额外帧字段。 |
| `Break`、`Continue`、`Exit` | 支持 | 跳转或返回前按逆序（LIFO）自动展开对应作用域内已激活的 `try..finally` 清理块。 |
| 跨 `Await` 的嵌套 `try..finally` | 支持 | 每次进入至多执行一次清理块并严格按 LIFO 逆序执行；循环重入时自动重置。 |
| 条件编译指令 | 支持 | 支持 `{$IFDEF}`、`{$IFNDEF}`、`{$ELSE}`、`{$ENDIF}`、`{$DEFINE}`、`{$UNDEF}`（配合 `-d<NAME>`）。 |
| 单单元多协程 | 支持 | 每个 `{ @coroutine }` 过程独立生成 `T<Name>Frame` 与 `Spawn<Name>`。 |

### 3.3 调用生成的代码

对于 `procedure RunMyTask(const AInput: TMyTaskInput)`，生成的单元会导出：

```pascal
type
  PRunMyTaskFrame = ^TRunMyTaskFrame;
  TRunMyTaskFrame = record
    State: Integer;
    AInput: TMyTaskInput;
    // Lifted locals, _ForEnd_N, ActiveFuture, ActiveSubId, CleanupActive/Done, FinalizeCount
  end;

function SpawnRunMyTask(const AInput: TMyTaskInput;
  AFinalizeCount: PInteger = nil): TCoroHandle;
```

使用方式与第一阶段手写状态机完全一致：

```pascal
LHandle := SpawnRunMyTask(LInput);
while LSched.Poll(64, 0) = 0 do
  ;
```

生成单元会自动补齐缺失的核心 `uses`（`MWQ.Coroutine.Types`、`MWQ.Coroutine.Core`、`MWQ.Coroutine.Event`、`MWQ.Coroutine.Future`、`MWQ.Coroutine.Scheduler`），并将 `unit <Name>;` 调整为与输出文件名一致。

---

## 4. 调试、行号映射与 SourceMap

每条降级语句均附带原始文件、1-based 行号、1-based 列号与状态号注释：

```pascal
          LFrame^.LIndex := 0; // @src sample_loop_finally.coro.pas:36:3 state=0
```

- **Delphi（`--emit-line`）：** 输出 `{$IFNDEF FPC}{$LINE 36 "sample_loop_finally.coro.pas"}{$ENDIF}`，供 Delphi 调试器断点与调用栈映射回 `.coro.pas`。
- **FPC / Lazarus（`-m <file.map>`）：** 因 FPC 3.2.2 忽略 `{$LINE}`，建议使用 `-m` 输出独立 SourceMap：

```text
# MWQ.Coroutine SourceMap (out_line -> src_file:line:col state=N)
60 -> compiler\tests\sample_loop_finally.coro.pas:61:11 state=-1
98 -> compiler\tests\sample_loop_finally.coro.pas:36:3 state=0
134 -> compiler\tests\sample_loop_finally.coro.pas:48:7 state=4
```

---

## 5. 诊断错误码速查

所有报错均采用 IDE 可点击定位格式 `file(line,col): error [CODE]: message`：

| 错误码 | 含义 | 处理方式 |
|---|---|---|
| `CORO000` | 未找到带 `{ @coroutine }` 的 `implementation` 过程 | 在实现区过程头上方添加 `{ @coroutine }`。 |
| `CORO001` | 协程内包含嵌套过程/函数 | 将辅助过程移至单元级作用域。 |
| `CORO002` | 协程内使用了 `with` 语句 | 改为显式字段限定访问。 |
| `CORO003` | 协程内使用了 `for..in` 循环 | 改为基于快照数组的下标 `for` 或 `while` 循环。 |
| `CORO004` | `finally` 或 `except` 块内包含 `Await` | 保持清理块同步，将异步操作移到 `try..finally` 之前。 |
| `CORO005` | 表达式中嵌入或多个 `Await` | 拆分为独立的 `Await(future);` 语句。 |
| `CORO006` | `try..except` 跨越 `Await` 暂停点 | 在 `Await` 恢复后检查 `TCoroFuture.Status` / `PeekError`，或将 `try..except` 限定在无暂停块内。 |
| `CORO007` | `Await` 参数个数错误 | 仅传入 1 个 `TCoroFuture` 表达式：`Await(LFuture);`。 |
| `CORO009` | 输出与输入同路径或会覆盖无横幅手写文件 | 指定独立的生成目录 `.pas` 路径（或手工移除旧非生成文件）。 |
| `CORO010` | 词法、条件编译或语法错误 | 按报错 `(line,col)` 修复 Pascal 语法或未闭合的 `{$IFDEF}`/`{$ENDIF}`。 |
| `CORO011` | 未知命令行参数 | 使用 `--help` 查看支持的参数。 |
| `CORO012` | 无法解析 `TCoroScheduler` 或 `for` 循环变量类型 | 提供 `TCoroScheduler` 参数或 `.Scheduler` 字段，并在 `var` 中声明循环变量。 |
| `CORO013` | 循环外使用 `Break` 或 `Continue` | 仅在 `while`/`for`/`repeat` 内使用。 |
| `CORO014` | `finally`/`except` 内使用 `Break`/`Continue`/`Exit`，或过程内使用带值 `Exit(v)` | 移除清理块内的非法跳转，并使用无参 `Exit;`。 |

---

## 6. 工程构建集成示例

### Delphi 构建前事件（`Project -> Options -> Build Events -> Pre-build events`）

```bat
"$(PROJECTDIR)\..\..\compiler\bin\MWQ.Coroutine.Compiler.exe" -i "$(PROJECTDIR)\src\MyTask.coro.pas" -o "$(PROJECTDIR)\gen\Gen.MyTask.pas" -m "$(PROJECTDIR)\gen\Gen.MyTask.map" --emit-line
```

### Lazarus（`Project Options -> Compiler Commands -> Execute Before`）

```bat
MWQ.Coroutine.Compiler.exe -i src\MyTask.coro.pas -o gen\Gen.MyTask.pas -m gen\Gen.MyTask.map -dFPC
```

将 `gen` 目录加入工程单元搜索路径，并确保 `*.coro.pas` 不直接加入工程编译列表。
