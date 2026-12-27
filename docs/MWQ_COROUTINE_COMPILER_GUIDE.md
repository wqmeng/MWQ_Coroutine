# MWQ.Coroutine Source Translator Usage Guide (M6)

[Chinese supplement](MWQ_COROUTINE_COMPILER_GUIDE_CN.md)

`MWQ.Coroutine.Compiler` is a standalone, zero-dependency Object Pascal source-to-source translator that compiles linear `{ @coroutine }` template files (`*.coro.pas`) into standard `.pas` state machines targeting the `MWQ_Coroutine` runtime core. Both the compiler executable and its generated `.pas` units build identically on Delphi (DCC32/DCC64) and Free Pascal / Lazarus (FPC 3.2.2+).

---

## 1. Building the Compiler

Run from the `MWQ_Coroutine` repository root (directing outputs to an isolated directory):

```powershell
# Delphi Win32
dcc32 -B -NSSystem -Ucompiler -N0out\dcc32 -Eout\dcc32 compiler\MWQ.Coroutine.Compiler.dpr

# Delphi Win64
dcc64 -B -NSSystem -Ucompiler -N0out\dcc64 -Eout\dcc64 compiler\MWQ.Coroutine.Compiler.dpr

# Free Pascal 3.2.2 (Win32)
fpc -B -Mdelphi -Fucompiler -FUout\fpc -FEout\fpc compiler\MWQ.Coroutine.Compiler.dpr
```

---

## 2. Command-Line Reference

```text
Single file: MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line] [--force] [--quiet]
Batch scan:  MWQ.Coroutine.Compiler --scan <src_dir> --out-dir <gen_dir> [--map-dir <map_dir>] [-d<DEFINE>] [--emit-line] [--force] [--quiet]
```

| Option | Required | Description |
|---|---|---|
| `-i <file>` | Single mode | Input `.coro.pas` template file. Never include `.coro.pas` directly in the target app build. |
| `-o <file>` | Single mode | Output standard `.pas` unit path. Must differ from `-i`. Written as **UTF-8 with BOM + CRLF**. |
| `-m <file>` | No | Optional SourceMap file mapping `<output_line> -> <src_file>:<line>:<col> state=<N>`. |
| `--scan <dir>` | Batch mode | Recursively discover all `*.coro.pas` templates under `<dir>` (automatically skipping `--out-dir`, `--map-dir`, and any already-generated file). |
| `--out-dir <dir>` | Batch mode | Persistent directory for generated `<UnitName>.pas` files (derived from each template's `unit <UnitName>;` header so callers simply `uses <UnitName>;`). |
| `--map-dir <dir>` | No | Optional persistent directory for `<UnitName>.map` SourceMap files during `--scan`. |
| `-d<NAME>` | No | Repeatable conditional define (for example `-dFPC`, `-dWIN64`, `-dDEBUG`). Controls `{$IFDEF}` / `{$IFNDEF}` / `{$ELSE}` / `{$ENDIF}`. |
| `--check` | No | Parse and validate only without writing output files. |
| `--emit-line` | No | Emit `{$IFNDEF FPC}{$LINE <line> "<file>"}{$ENDIF}` before lowered source statements for Delphi debugger line mapping (FPC 3.2.2 ignores `{$LINE}`). |
| `--force` | No | Force regeneration even when the output `.pas` matches the template's FNV-1a content hash and options. |
| `--quiet` | No | Suppress per-file `EMITTED` / `UP-TO-DATE` lines and print only errors and the final summary. |
| `-h`, `--help` | No | Print usage text and exit with code `0`. |

**Exit codes:** `0` = success, `1` = syntax/validation/overwrite error, `2` = invalid CLI arguments.

**Incremental reuse & anti-re-expansion:** Every generated `.pas` file is saved persistently and starts with:

```pascal
// @generated-by MWQ.Coroutine.Compiler
// Source: MyTask.coro.pas
// @coro-opts: defines= emit-line=1 hash=A1B2C3D4E5F60708
```

- **Reuse without rewriting:** Before expanding a template, the compiler checks the 64-bit FNV-1a hash of the `.coro.pas` bytes, active `-d` defines, `--emit-line` flag, and compiler binary timestamp. Unchanged templates reuse the existing `.pas` **without modifying its timestamp** (even after `git checkout` or `touch`), preventing unnecessary `.dcu`/`.ppu` recompiles.
- **No double expansion:** `--scan` skips `--out-dir` and `--map-dir` (even when nested inside `--scan`) and ignores any file carrying `// @generated-by`. Passing an already-generated file directly via `-i` is rejected with `CORO015`.
- **Overwrite safety:** If an output file already exists without `// @generated-by`, the compiler refuses to overwrite it (`CORO009`). Duplicate unit names under `--scan` are rejected with `CORO016`.

---

## 3. Writing `.coro.pas` Templates

### 3.1 Marking Coroutines and Providing a Scheduler

Place an ordinary `{ @coroutine }` comment within 3 lines above both the `interface` declaration and the `implementation` body of each coroutine procedure:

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

**Scheduler lookup rule:** The emitter resolves the `TCoroScheduler` expression automatically from:
1. The first parameter typed as `TCoroScheduler`, or
2. `<FirstParam>.Scheduler` (for example `AInput.Scheduler`).

If neither exists, the compiler reports `CORO012`.

### 3.2 Supported Syntax Subset

| Construct | Supported | Notes |
|---|---|---|
| Standalone `Await(futureExpr);` | Yes | Suspends on `TCoroFuture`, subscribes with `TCoroWaitToken`, unsubscribes on resume/cancel/finalize. |
| Assignments (`:=`, `+=`, `-=`, `*=`, `/=`) | Yes | Parameters and locals are lifted to typed fields on `T<Name>Frame`. |
| `if..then..else` | Yes | Lowered to states when containing `Await`/`Exit`/loop jumps; emitted inline otherwise. |
| `while..do` | Yes | Supports `Await`, `Break`, `Continue`, `Exit`. |
| `for..to` / `for..downto` | Yes | Evaluates end bound once into typed `_ForEnd_<N>` frame field; overflow-safe `Inc`/`Dec` step block. |
| `repeat..until` | Yes | `Continue` jumps to `until` condition; `Break` jumps past loop. |
| `case..of` (single, comma list, `a..b` range, `else`) | Yes | Native `case` dispatch preserves ordinal and enum types without extra fields. |
| `Break`, `Continue`, `Exit` | Yes | Unwinds enclosing active `try..finally` blocks in reverse (LIFO) order before branching/completing. |
| Nested `try..finally` spanning `Await` | Yes | Each active handler runs at most once per entry in LIFO order; resets on loop re-entry. |
| Conditional directives | Yes | `{$IFDEF}`, `{$IFNDEF}`, `{$ELSE}`, `{$ENDIF}`, `{$DEFINE}`, `{$UNDEF}` driven by `-d<NAME>`. |
| Multiple coroutines per unit | Yes | Each `{ @coroutine }` procedure generates its own `T<Name>Frame` and `Spawn<Name>`. |

### 3.3 Calling Generated Code

For a procedure `RunMyTask(const AInput: TMyTaskInput)`, the generated unit exports:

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

Spawn and drive it with `TCoroScheduler` exactly like a handwritten state machine:

```pascal
LHandle := SpawnRunMyTask(LInput);
while LSched.Poll(64, 0) = 0 do
  ;
```

The generated unit automatically injects missing core `uses` (`MWQ.Coroutine.Types`, `MWQ.Coroutine.Core`, `MWQ.Coroutine.Event`, `MWQ.Coroutine.Future`, `MWQ.Coroutine.Scheduler`) and adjusts `unit <Name>;` to match the output filename.

---

## 4. Debugging, Line Mapping, and SourceMaps

Every lowered statement carries a trailing source-location comment with original file, 1-based line, 1-based column, and state ID:

```pascal
          LFrame^.LIndex := 0; // @src sample_loop_finally.coro.pas:36:3 state=0
```

- **Delphi (`--emit-line`):** Emits `{$IFNDEF FPC}{$LINE 36 "sample_loop_finally.coro.pas"}{$ENDIF}` so Delphi breakpoints and stack traces resolve back to `.coro.pas`.
- **FPC / Lazarus (`-m <file.map>`):** Because FPC 3.2.2 ignores `{$LINE}`, use `-m` to generate a standalone SourceMap:

```text
# MWQ.Coroutine SourceMap (out_line -> src_file:line:col state=N)
60 -> compiler\tests\sample_loop_finally.coro.pas:61:11 state=-1
98 -> compiler\tests\sample_loop_finally.coro.pas:36:3 state=0
134 -> compiler\tests\sample_loop_finally.coro.pas:48:7 state=4
```

---

## 5. Diagnostic Reference

All errors use standard IDE-clickable format `file(line,col): error [CODE]: message`:

| Code | Meaning | Resolution |
|---|---|---|
| `CORO000` | No `{ @coroutine }` implementation procedure found | Add `{ @coroutine }` directly above the `implementation` procedure header. |
| `CORO001` | Nested procedure/function inside a coroutine | Move the helper routine to unit scope. |
| `CORO002` | `with` statement inside a coroutine | Replace `with` with explicit record/object qualifiers. |
| `CORO003` | `for..in` loop inside a coroutine | Replace with an index-based `for` or `while` loop over a snapshot array. |
| `CORO004` | `Await` inside `finally` or `except` | Keep cleanup blocks synchronous; perform async work before `try..finally`. |
| `CORO005` | Embedded or multiple `Await` calls in one expression | Split into standalone `Await(future);` statements. |
| `CORO006` | `try..except` spanning an `Await` suspension point | Inspect `TCoroFuture.Status` / `PeekError` after `Await`, or keep `try..except` inside a non-suspending block. |
| `CORO007` | `Await` called with wrong argument count | Pass exactly one `TCoroFuture` expression: `Await(LFuture);`. |
| `CORO009` | Output collides with input or existing handwritten file | Pick a separate generated `.pas` path (or remove the old non-generated file manually). |
| `CORO010` | Lexical, directive, or syntax error | Fix the reported Pascal syntax or unmatched `{$IFDEF}`/`{$ENDIF}` at `(line,col)`. |
| `CORO011` | Unknown command-line argument | Check CLI flags with `--help`. |
| `CORO012` | Cannot resolve `TCoroScheduler` or `for` loop variable type | Pass a `TCoroScheduler` parameter / `.Scheduler` input field, and declare `for` loop variables in `var`. |
| `CORO013` | `Break` or `Continue` outside any loop | Move inside `while`, `for`, or `repeat`. |
| `CORO014` | `Break`/`Continue`/`Exit` inside `finally`/`except`, or `Exit(value)` in a procedure | Remove illegal jumps from cleanup blocks and use bare `Exit;`. |
| `CORO015` | Input file already starts with `// @generated-by MWQ.Coroutine.Compiler` | Point `-i` at the original `.coro.pas` template, never at a generated `.pas` file. |
| `CORO016` | Two `.coro.pas` templates declare the same `unit <Name>;` under `--scan` | Give each `.coro.pas` template a unique Pascal unit name. |

---

## 6. Seamless IDE Pre-Build Integration

Use the provided wrapper scripts (`tools/coro-prebuild.bat` on Windows, `tools/coro-prebuild.sh` on Linux/macOS) for automatic zero-touch expansion during every IDE build:

- Automatically compiles and caches `compiler/bin/MWQ.Coroutine.Compiler.exe` on the first run (`dcc64` → `dcc32` → `fpc`, override with `MWQ_CORO_BUILD_TOOL`; force rebuild with `MWQ_CORO_REBUILD_COMPILER=1`).
- Runs incremental `--scan` so unchanged templates finish in milliseconds (`0 generated, N up-to-date`) and preserve existing `.pas` files for `.dcu`/`.ppu` reuse.
- Stops the IDE build on any error with clickable `file(line,col): error [CODE]: message` diagnostics.

### 6.1 Delphi RAD Studio (`Project -> Options -> Build Events -> Pre-build events`)

Set **Commands** to:

```bat
call "E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat" "$(PROJECTDIR)\src" "$(PROJECTDIR)\gen" --map-dir "$(PROJECTDIR)\gen" --emit-line
```

Or add directly inside `<PropertyGroup Condition="'$(Base)'!=''">` in your `.dproj`:

```xml
<PreBuildEvent><![CDATA[call "E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat" "$(PROJECTDIR)\src" "$(PROJECTDIR)\gen" --map-dir "$(PROJECTDIR)\gen" --emit-line]]></PreBuildEvent>
<PreBuildEventIgnoreExitCode>False</PreBuildEventIgnoreExitCode>
```

### 6.2 Lazarus (`Project Options -> Compiler Options -> Compiler Commands -> Execute Before`)

- **Command (Windows):**
  ```bat
  E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat src gen --map-dir gen -dFPC
  ```
- **Command (Linux/macOS):**
  ```sh
  /path/to/MWQ_Coroutine/tools/coro-prebuild.sh src gen --map-dir gen -dFPC
  ```
- Check **Compile** and **Build** under **Call on** (equivalent `.lpi` snippet inside `<CompilerOptions><Other><ExecuteBefore>`):

```xml
<ExecuteBefore>
  <Command Value="E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat src gen --map-dir gen -dFPC"/>
  <CompileReasons Run="False"/>
</ExecuteBefore>
```

Add `gen` to the project unit search path (`-U` / `-Fu`) and keep `*.coro.pas` out of the compiled project unit list. Existing generated `.pas` files in `gen` remain persistent and are reused automatically whenever their source `.coro.pas` templates have not changed.

### 6.3 One-Click IDE Menu Toggle (Recommended — No Manual Commands)

Installing the lightweight design-time package removes the need to type Pre-Build commands or search paths by hand. It adds an **Enable / Disable MWQ Coroutine CodeGen** toggle directly to the IDE (just like `Enable Skia`).

#### Installation

- **Delphi (Win32 & Win64 IDE):**
  1. Open `packages/delphi/MWQ.Coroutine.Design.dproj`.
  2. Select the target platform matching your **IDE bitness** (**Win32** for 32-bit RAD Studio IDE, **Win64** for 64-bit RAD Studio IDE).
  3. Build and **Install** (`Project Manager -> Right-click -> Install`, or `Component -> Install Packages` pointing at `packages/delphi/bin/<Platform>/Release/MWQ.Coroutine.Design.bpl`).
  4. Right-click any `.dproj` in **Project Manager** to toggle **Enable / Disable MWQ Coroutine CodeGen**, then press `Ctrl+S` to save the `.dproj`.
- **Lazarus:**
  1. Open `packages/lazarus/mwq_coroutine_design.lpk` (`Package -> Open Package File`).
  2. Click **Use -> Install** and allow Lazarus to rebuild the IDE.
  3. Toggle via **Project -> Enable/Disable MWQ Coroutine CodeGen** or the **Project Inspector** popup menu, then save the `.lpi`.

#### What Happens Automatically on Enable vs Disable

| Action | Delphi (`.dproj` `Base` config) | Lazarus (`.lpi` compiler options) |
|---|---|---|
| **Enable** | Appends `call "<repo>\tools\coro-prebuild.bat" "$(PROJECTDIR)\." "$(PROJECTDIR)\coro_gen" --map-dir "$(PROJECTDIR)\coro_gen" --emit-line` to `PreBuildEvent` (preserving existing user commands), sets `PreBuildEventCancelOnError=True`, adds `coro_gen` to `DCC_UnitSearchPath`, and marks the project modified. | Appends `"<repo>\tools\coro-prebuild.bat" . coro_gen --map-dir coro_gen --emit-line -dFPC` (`.sh` on POSIX) to `ExecuteBefore.Command` (preserving existing commands via `&&`), sets `CompileReasons := crAll`, adds `coro_gen` to `OtherUnitFiles`, and marks project/options modified. |
| **Disable** | Removes only the `coro-prebuild` segment from `PreBuildEvent` (clears `PreBuildEventCancelOnError` only if empty) and removes `coro_gen` from `DCC_UnitSearchPath`. Existing user commands and paths stay intact. | Removes only the `coro-prebuild` segment from `ExecuteBefore.Command` and removes `coro_gen` from `OtherUnitFiles`. Existing user commands and paths stay intact. |
| **Disk safety** | Never deletes already-generated `.pas` / `.map` files in `coro_gen/`. | Never deletes already-generated `.pas` / `.map` files in `coro_gen/`. |

> **Why `"$(PROJECTDIR)\."` and `"$(PROJECTDIR)\coro_gen"` on Delphi?** `$(PROJECTDIR)` has no trailing backslash in RAD Studio MSBuild, while older environments may include one. Including `\` prevents `01_config_readercoro_gen`, and appending `.` ensures a trailing `\` never escapes the closing quote (`\"`).

#### Scanning Logic, Output Layout & Search Path

1. **Template Scanning (`--scan`):**
   - Recursively walks the **project root directory and all subdirectories** (it does **not** walk upward into parent or sibling directories such as `..\templates`—see Section 6.4).
   - Matches files ending in `.coro.pas` (case-insensitive).
   - Automatically skips the output directory (`coro_gen/`), any `--map-dir`, and any file already starting with `// @generated-by MWQ.Coroutine.Compiler` (anti-re-expansion).
   - Rejects duplicate `unit <Name>;` declarations inside the scan root with `CORO016`.
   - If zero `.coro.pas` files exist under the project root, the build completes cleanly without creating an empty `coro_gen/` folder.
2. **Generated Output Storage (`coro_gen/`):**
   - Each template emits `<ProjectDir>\coro_gen\<UnitName>.pas` (using the unit name declared in `unit <Name>;`) and `<ProjectDir>\coro_gen\<UnitName>.map` (SourceMap).
   - Output files use **UTF-8 with BOM + CRLF** and carry a 64-bit FNV-1a source/options fingerprint in `// @coro-opts:`.
   - Unchanged templates are skipped in milliseconds (`0 generated, N up-to-date`) and preserve existing `.pas` files and timestamps so `.dcu`/`.ppu` caches remain valid.
3. **Automatic Search Path Wiring:**
   - **Enable** automatically appends `coro_gen` to `DCC_UnitSearchPath` (Delphi `Base` config) or `OtherUnitFiles` (Lazarus), deduplicating case-insensitively and ignoring leading `.\` or trailing slashes.
   - Because `coro_gen` is on the search path, normal units simply write `uses MyWorkflow;` and invoke `Spawn<CoroutineName>(...)` with full IDE Code Insight—never add `*.coro.pas` to the compiled project unit list.
   - **Disable** removes only the `coro_gen` entry while preserving every other search path in its original order.
4. **Projects Whose Templates Live Outside the Project Root:**
   - For multi-target demos or shared template trees (such as `demo/dsl/vcl/CoroDslVcl.dproj` referencing `demo/dsl/templates/`), either let the owning package expand into its own `gen/` and reference that folder as regular `.pas` source (recommended, Section 6.4), or edit the Pre-Build command paths explicitly in Project Options (Sections 6.1–6.2).

### 6.4 Cross-Package Sharing & Ownership Rules

Because `*.coro.pas` expands into ordinary Pascal units, treat templates under the same uniqueness and ownership model as `.pas` units in Delphi/FPC packages:

1. **Global Unit-Name Uniqueness:** `--scan` enforces uniqueness inside one scan root (`CORO016`), and the compiler refuses to overwrite non-generated units (`CORO009`) or re-expand generated files (`CORO015`). Across packages, prefix template unit names by package/module (for example `MWQ.Order.Workflow.coro.pas` -> `unit MWQ.Order.Workflow;`) so two packages never emit colliding `<UnitName>.pas` files.
2. **Single Ownership (Owner Expands Once):** Whichever package (`.dpk` / `.lpk`) or project owns a `.coro.pas` template enables Pre-Build and expands it into **its own** `coro_gen/` directory. Downstream consumers only reference the owner's persisted `coro_gen/` as regular `.pas` source—they must not scan or write into another package's templates/output directory (avoiding parallel-build write races and conflicting `-d` macro expansions).
3. **App-Specific Defines Exception:** If a shared template genuinely must be expanded with different `-d` defines per app, pass the template directory explicitly and write outputs into each app's **private** `$(PROJECTDIR)coro_gen\` directory rather than sharing one writable `gen/` folder.
