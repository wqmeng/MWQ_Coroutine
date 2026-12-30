# 07_sqlite_bench — SqliteNative 全面功能测试与 FireDAC 性能对比

独立控制台基准项目，全面验证 [MWQ.Coroutine.SqliteNative.pas](../../../adapters/MWQ.Coroutine.SqliteNative.pas) 的功能正确性与并发安全性，并在统一 PRAGMA 配置（`WAL`、`synchronous=NORMAL`、`temp_store=MEMORY`、`cache_size=-4096`、`busy_timeout=5000`）下与 FireDAC `TFDQuery` 进行公平对比。

## 测试覆盖

1. **功能与边界回归**：
   - `BLOB`（二进制、64KB 大块、0 字节空 BLOB、NULL、`BindBlobRaw`）
   - 命名参数（`:name`、裸名、`@name`、`$name`、UTF-8 中文、缺参/空参异常）
   - 事务提交 / 回滚 / `Changes`
   - 只读连接（写必拦截）与 `TCoroSqlitePool` 上限 / `Shutdown` 边界
   - WAL 并发：1 写线程 + 4 读池线程
   - 跨引擎数据一致性：FireDAC 写入 → 关闭后 Native 读取逐字段/逐字节对比（含 UTF-8 emoji、Double、BLOB）
2. **性能对比基准**：
   - `BatchInsert`（单事务批量写入 10,000 行，含 1KB BLOB）：`ByName` 与 `CachedIdx`
   - `PointLookup`（主键点查 2,000 次）：对比 FireDAC **复用 Query** 和 **每次 Create/Free**
   - `RangeScan`（全表多行扫描 10,000 行 × 3 轮）
   - `BatchUpdate`（单事务主键更新 5,000 行）
   - `NewsPage`（`ORDER BY ts DESC LIMIT 100 OFFSET ...` × 100 次）
   - 可选 `--real-db=<path>`（自动复制到临时目录测试，不触碰原库）

## 内置 SQLite DLL（官方 3.55.0）

- `bin\win32\sqlite3.dll`（32 位，官方 `sqlite-dll-win-x86-3550000.zip`）
- `bin\win64\sqlite3.dll`（64 位，官方 `sqlite-dll-win-x64-3550000.zip`）

默认按编译位数自动查找同目录 `sqlite3.dll`、`bin\win32|win64\sqlite3.dll` 或上级目录 `..\bin\win32|win64\sqlite3.dll`。

## 编译与运行

```powershell
# Win32（自动使用 bin\win32\sqlite3.dll）
dcc32 -B -NSSystem;Winapi;Data;FireDAC -Eout32 -N0out32 "-U..\..\..\adapters;." SqliteBenchDemo.dpr
.\out32\SqliteBenchDemo.exe

# Win64（自动使用 bin\win64\sqlite3.dll）
dcc64 -B -NSSystem;Winapi;Data;FireDAC -Eout64 -N0out64 "-U..\..\..\adapters;." SqliteBenchDemo.dpr
.\out64\SqliteBenchDemo.exe
```

## 可选参数

- `--sqlite=<path>`：匹配的 `sqlite3.dll` 路径（请勿使用 Win32 `System32\winsqlite3.dll`，其为 `stdcall`）
- `--real-db=<path>`：附加真实 `symbol.db3`（含 `SymbolFundamentalHistory` 表）对比
- `--rows=10000` / `--lookups=2000` / `--scans=3` / `--updates=5000` / `--pages=100`
- `--workdir=<dir>`：指定临时库目录（默认系统临时目录并在退出后删除）
- `--out=<report.txt>`：保存 UTF-8 报告文件
