# MWQ_Coroutine 独立实战示例项目

[英文主文档](README.md)

这里提供 **6 个小而完整的独立示例工程**，按**由简到繁**排列，每个目录都像真实项目一样包含主程序、普通 `AsyncOps.pas`、线性 `.coro.pas` 协程模板和自动生成的 `coro_gen/` 目录（直接兼容 IDE 插件的一键开关规则）。

## 示例一览

| 目录 | 类型 | 演示模式 | 业务功能 |
|---|---|---|---|
| `01_config_reader/` | 控制台（Delphi & FPC） | 单次 `Await`（最简入门） | 后台线程异步读取 `sample_config.ini`，完成后在所属线程打印内容。 |
| `02_batch_formula/` | 控制台（Delphi & FPC） | 批量扇出/汇总（100 路） | 在 4 线程环形缓冲池上并发计算 100 组公式并校验累加结果完全一致。 |
| `03_http_retry_cancel/` | Delphi VCL GUI | `for` 重试 + `Exit` + 取消 | 访问内置回环 HTTP 服务（也可改任意 URL），模拟前 2 次瞬时失败、第 3 次成功，带 50ms 界面心跳与实时 **Cancel** 按钮。 |
| `04_http_to_sqlite/` | Delphi VCL GUI | 两段式串行 `Await` | 从内置回环 JSON 服务（或任意 URL）拉取报价 → 解析 JSON → 写入原生 SQLite3（`TCoroSqliteConn`/`TCoroSqliteStmt`）→ 回读最新记录并刷新界面。 |
| `05_batch_sort/` | 控制台（Delphi & FPC） | 并行分块排序 + 归并 | 将 20,000 条字符串分为 8 块并发排序，在所属线程完成 K 路归并并校验严格升序。 |
| `06_batch_file_hash/` | Delphi VCL GUI | 批量文件 I/O + 进度条 + 取消 | 扫描指定目录（默认 `src/`），4 线程并发计算 SHA-256 哈希（`THashSHA2`），实时更新进度条并支持取消。 |
| `07_sqlite_bench/` | 控制台（Delphi Win32/Win64） | 直连 SQLite 功能回归 + 性能对比 | 全面验证 `MWQ.Coroutine.SqliteNative`（BLOB、命名参数、事务、只读池、并发 WAL、跨引擎一致性），并与 FireDAC `TFDQuery` 对比批量写/点查/扫描/更新/分页性能。 |

## 每个示例的标准目录结构

```text
demo/examples/<nn_name>/
├── <App>.dpr                      # 主程序入口（uses coro_gen\<Unit>.pas）
├── <Unit>.AsyncOps.pas            # 普通 Pascal：封装 StartXxx() -> TCoroFuture 与后台工作池
├── <Unit>.Workflow.coro.pas       # 纯线性 { @coroutine } 业务流程（推荐从这里开始看）
└── coro_gen/
    ├── <Unit>.Workflow.pas        # 自动展开的状态机单元（持久化复用）
    └── <Unit>.Workflow.map        # SourceMap 位置映射
```

## 重新展开模板

在任意示例目录下执行：

```bat
..\..\..\tools\coro-prebuild.bat . coro_gen --map-dir coro_gen --emit-line
```

## 命令行编译参考

```powershell
# 控制台示例（01、02、05）— Delphi Win32 / Win64
dcc64 -B -NSSystem;Winapi;System.Win -Eout -N0out "-U..\..\..\src;.;coro_gen" ConfigReader.dpr

# 控制台示例 — FPC 3.2.2（开启 HeapTrc 泄漏检测）
fpc -B -Mdelphi -gh -Fu..\..\..\src -Fu. -Fucoro_gen -FUout -FEout ConfigReader.dpr

# VCL 示例（03、04、06）附加搜索路径：
#   03: ..\..\common        （复用 TDemoLoopbackServer）
#   04: ..\..\..\adapters   （使用 MWQ.Coroutine.SqliteNative；支持 --sqlite=<path\to\sqlite3.dll>）
#   06: 无额外依赖（使用 RTL System.Hash）
```

三个 VCL 示例均支持 `--auto-run-and-exit` 与 `--out=<report.txt>` 无头自测（`04` 另支持 `--sqlite=<dll>` 与 `--db=<path>`，`06` 另支持 `--dir=<folder>`）。
