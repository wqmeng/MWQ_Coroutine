# MWQ.Coroutine 源码转换器使用指南（M6）

[英文主文档](MWQ_COROUTINE_COMPILER_GUIDE.md)

`MWQ.Coroutine.Compiler` 是一个独立、零外部依赖的 Object Pascal 源码到源码转换器，将线性编写的 `{ @coroutine }` 模板文件（`*.coro.pas`）编译为标准 `.pas` 状态机单元，直接对接 `MWQ_Coroutine` 运行时内核。转换器本体和生成的 `.pas` 代码均可在 Delphi（DCC32/DCC64）与 Free Pascal / Lazarus（FPC 3.2.2+）上通用编译。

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
单文件模式：MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line] [--force] [--quiet]
批量增量模式：MWQ.Coroutine.Compiler --scan <src_dir> --out-dir <gen_dir> [--map-dir <map_dir>] [-d<DEFINE>] [--emit-line] [--force] [--quiet]
```

| 参数 | 必填 | 说明 |
|---|---|---|
| `-i <file>` | 单文件模式 | 输入的 `.coro.pas` 模板文件。不要将 `.coro.pas` 直接加入目标工程编译。 |
| `-o <file>` | 单文件模式 | 输出的标准 `.pas` 单元路径，不能与 `-i` 相同。输出固定为 **UTF-8 with BOM + CRLF**。 |
| `-m <file>` | 否 | 可选 SourceMap 路径，记录 `<输出行号> -> <源文件>:<行>:<列> state=<状态号>`。 |
| `--scan <dir>` | 批量模式 | 递归扫描 `<dir>` 下全部 `*.coro.pas` 模板（自动跳过 `--out-dir`、`--map-dir` 及已生成文件）。 |
| `--out-dir <dir>` | 批量模式 | 持久化保存展开后的 `<UnitName>.pas`（自动按模板首行 `unit <UnitName>;` 命名，业务代码直接 `uses <UnitName>;` 复用）。 |
| `--map-dir <dir>` | 否 | 批量模式下可选的 `<UnitName>.map` SourceMap 持久输出目录。 |
| `-d<NAME>` | 否 | 可重复传入的条件编译符号（如 `-dFPC`、`-dWIN64`、`-dDEBUG`），用于控制 `{$IFDEF}` / `{$IFNDEF}` / `{$ELSE}` / `{$ENDIF}`。 |
| `--check` | 否 | 仅解析与校验，不写入输出文件。 |
| `--emit-line` | 否 | 在降级语句前输出 `{$IFNDEF FPC}{$LINE <line> "<file>"}{$ENDIF}` 供 Delphi 调试器映射源码行号（FPC 3.2.2 会忽略 `{$LINE}`）。 |
| `--force` | 否 | 忽略增量缓存，强制重新展开全部目标文件。 |
| `--quiet` | 否 | 精简输出，仅打印错误信息与最终汇总行。 |
| `-h`, `--help` | 否 | 打印用法并以退出码 `0` 退出。 |

**退出码：** `0` = 成功，`1` = 语法/校验/防覆盖错误，`2` = 命令行参数错误。

**增量复用与防二次展开机制：** 每个展开后的 `.pas` 单元会持久化保存，前 3 行固定写入：

```pascal
// @generated-by MWQ.Coroutine.Compiler
// Source: MyTask.coro.pas
// @coro-opts: defines= emit-line=1 hash=A1B2C3D4E5F60708
```

- **未改动直接复用（不重写文件）：** 展开前校验模板字节的 64 位 FNV-1a 内容哈希、当前 `-d` 条件宏、`--emit-line` 选项及转换器时间戳。未变化的模板直接复用已有 `.pas` 且**保持原文件修改时间不变**（即使执行过 `git checkout` 或 `touch`），避免触发 Delphi/Lazarus 级联重编 `.dcu`/`.ppu`。
- **杜绝重复二次展开：** `--scan` 自动排除 `--out-dir` 与 `--map-dir`（即使输出目录嵌套在扫描目录内部），并自动忽略含 `// @generated-by` 横幅的文件；若通过 `-i` 误传已展开文件，直接报 `CORO015` 拒绝二次展开。
- **防误覆盖与重名保护：** 目标 `.pas` 已存在但不含 `// @generated-by` 横幅时拒绝覆盖（`CORO009`）；`--scan` 中多个模板声明相同 `unit` 名时报 `CORO016`。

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

使用方式与手写状态机（直用运行时 API）完全一致：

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
| `CORO015` | 输入文件已带 `// @generated-by MWQ.Coroutine.Compiler` 横幅 | 将 `-i` 指向原始 `.coro.pas` 模板，不要对已展开 `.pas` 二次展开。 |
| `CORO016` | `--scan` 扫描到两个 `.coro.pas` 声明了同名 `unit` | 为每个模板单元指定唯一的 `unit` 名称。 |

---

## 6. IDE 无感自动展开（构建前命令集成）

直接使用仓库自带的预构建脚本（Windows：`tools/coro-prebuild.bat`，Linux/macOS：`tools/coro-prebuild.sh`），每次在 IDE 中点击 Build / Compile 时即可无感自动展开模板：

- 首次运行自动编译并缓存 `compiler/bin/MWQ.Coroutine.Compiler.exe`（自动探测 `dcc64` → `dcc32` → `fpc`，可用环境变量 `MWQ_CORO_BUILD_TOOL` 指定，设 `MWQ_CORO_REBUILD_COMPILER=1` 可强制重编转换器）。
- 后续构建直接走原生 `--scan` 增量校验，未变化模板毫秒级跳过（`0 generated, N up-to-date`）并持久复用已展开的 `.pas` 文件，不破坏 `.dcu`/`.ppu` 缓存。
- 若模板有错误，直接中断构建并在 IDE 消息栏输出可双击跳转的 `file(line,col): error [CODE]: message`。

### 6.1 Delphi RAD Studio（`Project -> Options -> Build Events -> Pre-build events`）

在 **Commands** 中填入一行即可：

```bat
call "E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat" "$(PROJECTDIR)\src" "$(PROJECTDIR)\gen" --map-dir "$(PROJECTDIR)\gen" --emit-line
```

也可直接写入 `.dproj` 的 `<PropertyGroup Condition="'$(Base)'!=''">` 节点：

```xml
<PreBuildEvent><![CDATA[call "E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat" "$(PROJECTDIR)\src" "$(PROJECTDIR)\gen" --map-dir "$(PROJECTDIR)\gen" --emit-line]]></PreBuildEvent>
<PreBuildEventIgnoreExitCode>False</PreBuildEventIgnoreExitCode>
```

### 6.2 Lazarus（`Project Options -> Compiler Options -> Compiler Commands -> Execute Before`）

- **Windows 命令：**
  ```bat
  E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat src gen --map-dir gen -dFPC
  ```
- **Linux/macOS 命令：**
  ```sh
  /path/to/MWQ_Coroutine/tools/coro-prebuild.sh src gen --map-dir gen -dFPC
  ```
- 勾选 **Compile** 与 **Build**（对应 `.lpi` 的 `<CompilerOptions><Other><ExecuteBefore>`）：

```xml
<ExecuteBefore>
  <Command Value="E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat src gen --map-dir gen -dFPC"/>
  <CompileReasons Run="False"/>
</ExecuteBefore>
```

将持久输出目录 `gen` 加入工程单元搜索路径（`-U` / `-Fu`），同时不要将 `*.coro.pas` 加入工程编译单元列表。已展开的 `.pas` 会保存在 `gen` 目录中持久复用，仅在对应模板内容或条件编译参数变化时增量更新。

### 6.3 IDE 一键启用/禁用插件（推荐，免手动配置命令行）

安装对应的轻量设计期包后，无需再手工填写预构建命令与搜索路径，在 IDE 项目菜单中即可像 `Enable Skia` 一样一键 **Enable / Disable MWQ Coroutine CodeGen**。

#### 安装步骤

- **Delphi（同时支持 Win32 与 Win64 IDE）：**
  1. 打开 `packages/delphi/MWQ.Coroutine.Design.dproj`。
  2. 选择与**当前 IDE 位数一致**的平台（32 位 RAD Studio 选 **Win32**，64 位 IDE 选 **Win64**）。
  3. 编译并安装（在 Project Manager 右键 **Install**，或在 `Component -> Install Packages` 中选择 `packages/delphi/bin/<Platform>/Release/MWQ.Coroutine.Design.bpl`）。
  4. 在 **Project Manager** 中右键任意 `.dproj`，点击 **Enable / Disable MWQ Coroutine CodeGen**，然后按 `Ctrl+S` 保存 `.dproj`。
- **Lazarus：**
  1. 打开 `packages/lazarus/mwq_coroutine_design.lpk`（`Package -> Open Package File`）。
  2. 点击 **Use -> Install** 并重新编译 IDE。
  3. 通过 **Project -> Enable/Disable MWQ Coroutine CodeGen** 或 **Project Inspector** 右键菜单一键切换，然后保存 `.lpi`。

#### 启用 / 禁用时的自动行为

| 操作 | Delphi（`.dproj` `Base` 配置） | Lazarus（`.lpi` 编译选项） |
|---|---|---|
| **启用（Enable）** | 向 `PreBuildEvent` 追加 `call "<repo>\tools\coro-prebuild.bat" "$(PROJECTDIR)\." "$(PROJECTDIR)\coro_gen" --map-dir "$(PROJECTDIR)\coro_gen" --emit-line`（保留原有命令），置 `PreBuildEventCancelOnError=True`，向 `DCC_UnitSearchPath` 加入 `coro_gen`，并标记项目已修改。 | 向 `ExecuteBefore.Command` 追加 `"<repo>\tools\coro-prebuild.bat" . coro_gen --map-dir coro_gen --emit-line -dFPC`（POSIX 下为 `.sh`，原有命令以 `&&` 保留），置 `CompileReasons := crAll`，向 `OtherUnitFiles` 加入 `coro_gen`，并标记项目与编译选项已修改。 |
| **禁用（Disable）** | 仅精确移除 `PreBuildEvent` 中的 `coro-prebuild` 片段（仅在清空时复位 `PreBuildEventCancelOnError`），并从 `DCC_UnitSearchPath` 移除 `coro_gen`。用户其他命令与路径原样保留。 | 仅精确移除 `ExecuteBefore.Command` 中的 `coro-prebuild` 片段，并从 `OtherUnitFiles` 移除 `coro_gen`。用户其他命令与路径原样保留。 |
| **磁盘文件安全** | 不删除 `coro_gen/` 中已生成的 `.pas` / `.map` 文件。 | 不删除 `coro_gen/` 中已生成的 `.pas` / `.map` 文件。 |

> **为什么 Delphi 端写 `"$(PROJECTDIR)\."` 和 `"$(PROJECTDIR)\coro_gen"`？** RAD Studio MSBuild 中 `$(PROJECTDIR)` 末尾**不带**反斜杠，而部分旧环境可能自带。显式加 `\` 可避免目录被拼成 `01_config_readercoro_gen`，末尾加 `.` 则保证即便有尾斜杠也不会转义引号（`\"`）。

#### 代码扫描逻辑、输出目录与搜索路径说明

1. **代码扫描逻辑（`--scan`）：**
   - 递归扫描**当前项目根目录及其所有子目录**（**不会**向上回溯上级目录或 `..\templates` 等兄弟目录，原因见 6.4 节）。
   - 仅识别后缀为 `.coro.pas` 的模板文件（不区分大小写）。
   - 自动跳过输出目录（`coro_gen/`）、`--map-dir` 目录，以及文件头已带 `// @generated-by MWQ.Coroutine.Compiler` 横幅的文件（防二次展开）。
   - 若同一次扫描内出现两个声明同名 `unit <Name>;` 的模板，直接报 `CORO016` 中断构建。
   - 若当前项目根目录下没有 `.coro.pas` 文件，预构建正常返回 `0`，不会创建空的 `coro_gen/` 目录。
2. **生成文件存放目录（`coro_gen/`）：**
   - 按模板内声明的单元名输出到 `<项目根目录>\coro_gen\<UnitName>.pas`，同步输出 SourceMap 到 `<项目根目录>\coro_gen\<UnitName>.map`。
   - 产物固定为 **UTF-8 with BOM + CRLF**，顶部 `// @coro-opts:` 记录 64 位 FNV-1a 内容与编译参数哈希。
   - 未变更的模板毫秒级跳过（`0 generated, N up-to-date`），保留既有 `.pas` 与时间戳，避免破坏 `.dcu`/`.ppu` 增量编译缓存。
3. **自动维护 Search Path：**
   - **Enable** 时自动将 `coro_gen` 加入 `DCC_UnitSearchPath`（Delphi `Base` 配置）或 `OtherUnitFiles`（Lazarus），内部按大小写不敏感与去除前导 `.\`/尾斜杠规则自动去重。
   - 业务单元只需 `uses MyWorkflow;` 即可直接调用自动生成的 `Spawn<协程名>(...)` 并享有完整 IDE 代码补全；**不要**将 `*.coro.pas` 加入工程编译单元列表。
   - **Disable** 时仅移除 `coro_gen` 项，其余路径保持原有顺序不变。
4. **模板位于项目根目录之外的情况：**
   - 对于多端共用模板的工程（如 `demo/dsl/vcl/CoroDslVcl.dproj` 引用同级 `demo/dsl/templates/`），推荐按 6.4 节由**模板所属包/目录自己展开到自身的 `gen/`**，下游工程只引用该 `gen/` 目录；或按 6.1–6.2 节在工程选项中显式指定源目录与输出目录。

### 6.4 跨包/跨项目共享与所有权规范

`*.coro.pas` 最终会展开为普通 Pascal 单元，跨包与跨项目共享时请与 Delphi/FPC 原生包单元保持一致的约束：

1. **单元名全局唯一：** 单次 `--scan` 内编译器已强制拦截重名（`CORO016`），并禁止覆盖手写 `.pas`（`CORO009`）和二次展开生成文件（`CORO015`）。跨包时请按包/模块加前缀命名（例如 `MWQ.Order.Workflow.coro.pas` → `unit MWQ.Order.Workflow;`），避免不同包展开出同名 `<UnitName>.pas`。
2. **单一所有权（谁拥有，谁展开）：** `.coro.pas` 归属哪个包（`.dpk` / `.lpk`）或项目，就只由**该包自己**启用 Pre-Build 展开到**自己的** `coro_gen/`。下游消费方只把该包持久化的 `coro_gen/` 当普通 `.pas` 加入搜索路径，不再扫描或写入其他包的模板与生成目录（避免并行构建写冲突和 `-d` 宏互相覆盖）。
3. **按应用宏分别展开的例外：** 仅当同一份模板必须按不同 App 的 `-d` 宏分别展开时，才显式指定源目录，且每个 App **必须输出到各自私有的 `$(PROJECTDIR)coro_gen\`**，禁止多个工程共写同一个 `gen/` 目录。
