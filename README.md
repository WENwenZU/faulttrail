# FaultTrail

可重放的 Git 回归定位器。首轮只做一件可检查的事：**在一段线性提交序列上，用
显式证据推断"首次异常位置"的候选集合，并给出下一步建议；状态可保存、可重放。**

核心三个包（`version` / `engine` / `session`）不含文件 IO、不调用进程、不读取 Git
仓库、不执行测试命令；它们接收调用方给出的、按顺序排列且互不相同的提交标识。

真正读 Git 的是命令行：`start --repo ... --from ... --to ...` 会用只读的
`git rev-parse` / `git rev-list --first-parent` 取一段主线区间，再把标识交给核心。
也可以跳过 Git，用 `--sequence` 直接给列表。两种方式都只做人工判定，不执行目标
项目的测试命令。

## 为什么不是 `git bisect` 的包装

Git 的 bisect 已经具备自动执行（`git bisect run`）、`skip`（含 125 退出码）、
`git bisect log` 与 `git bisect replay`。这些能力在本项目里不被当作创新。

FaultTrail 的差异在证据模型，而不是命令转发：

- 记录的是**证据**而不是当前区间：good / bad 约束边界，skip / unknown 只表示
  "没有可靠判定"，不缩小候选集合。
- 同一提交的同类证据幂等；good 与 bad 冲突时**显式返回冲突并指向两条记录**，
  不做"最后写入覆盖"，也不做多数投票。
- 结果总是**候选集合**：唯一、需观察、歧义、冲突、信息不足、预算耗尽六种。
  信息不足时返回信息不足，不猜端点。
- 会话是**追加式事件日志**：修正必须是对某条记录的显式撤销事件，原始记录仍然
  留在日志里；快照绑定提交序列与语义版本，换序列恢复会被拒绝。

## 语义模型

序列 `v0 … v(n-1)` 从旧到新，`k` 为隐藏的首次异常位置：

```
v0 … v(k-1) 正常        vk … v(n-1) 异常        0 ≤ k ≤ n-1
```

- good(i) ⇒ `k > i`；bad(i) ⇒ `k ≤ i`。
- `G = max{good 位置}`，`B = min{bad 位置}`；相容集合为 `G < k ≤ B`。
- 缺少 good 或 bad 端点 ⇒ **信息不足**；`G ≥ B` ⇒ **冲突**（同一提交既 good 又
  bad 也走这条）。
- 候选集合为 1 ⇒ **唯一定位**；否则取候选区间内最靠近中点的可测提交 ⇒
  **需观察**；候选都在当前重试策略下不可再测 ⇒ **歧义**。

单调性前提是"目标性质只发生一次 good→bad 转变"。真实仓库的修好又坏不在首版
保证范围内；有限观察一致也不能证明全历史单调。

## 输入约束

- 提交标识限定为**可打印 ASCII**（`0x21..0x7e`），非空、不重复；`v0` 与完整哈希
  同样有效，不强制长度。超出范围的字符返回 `IdHasControl` / `IdNotAscii`，
  补充平面字符不会触发 panic。
- 长度、证据条数、计算步数都有可注入上限，超限返回未完成状态。

## 结果类型

| 构造子 | 含义 |
| --- | --- |
| `NeedObservation` | 建议某个尚可测试的位置，附候选区间与两个分支的收缩结果 |
| `Located` | 所有相容位置只剩一个 |
| `Ambiguous` | 仍有多个候选，且都不可再测，附每个候选被阻塞的原因 |
| `Conflict` | 返回导致矛盾的 good / bad 两条记录 |
| `Insufficient` | 缺少端点，不猜 |
| `Budget` | 达到注入的步数预算，未完成 |

非法输入不进入这一层：空序列、重复标识、非正预算、越界记录在构造或记录阶段就被
拒绝（`SeqError` / `InvalidReport` / `RecordError`），既不产生结果，也不留下部分
状态。

## 探测结果的分类

`Probe` 到 `Verdict` 的映射是显式的：`Passed → Good`、`Failed → Bad`，
`BuildFailed / TimedOut / Skipped → Skip`，`Undetermined → Unknown`。
**构建失败或超时的版本不会被判成目标功能 bad。**

## 快速开始

```bash
# 从 Mooncakes 安装（0.1.0 起）：
#   moon add WENwenZU/faulttrail@0.1.0
# 从源码运行需要 MoonBit 工具链（当前验证于 moonc v1.0.0-rc2+ca74ebe6d；初始基线为 moonc 0.10.18）
moon check --target js --deny-warn
moon check --target wasm --deny-warn
moon build --target js
moon build --target wasm
moon test  --target js
moon test  --target wasm
moon run --target js examples/first_parent
moon run --target js cmd/faulttrail -- help
```

`examples/first_parent` 读取一份真实的 `git log --first-parent --reverse
--format="%H %s"` 输出（合成仓库，8 个 first-parent 提交，含一个合并提交），
把顺序交给核心，走一遍调查并逐项自检。

## 公开复现

```bash
moon run --target js examples/git_import
```

它在 `examples/git_import/out/` 里现场创建一个合成仓库（9 个提交，其中 8 个在主线，
`v4` 是合并提交，另有 1 个旁支提交），导入 `main~7..main`，然后跑完端点记录、建议、
撤销、重记与重放，并检查缺失仓库、旁支起点、反序区间、单提交区间和含空格的路径。
输出为 PASS/FAIL 清单，全部通过时退出 0。

不需要预先准备仓库；合成身份只写在该临时仓库的本地配置里，仓库输出目录已被
`.gitignore` 忽略。

仓库还带一个 GitHub Actions 工作流（`.github/workflows/check.yml`）：在两个后端跑
严格检查与测试，并运行上面两个示例。它需要在 GitHub 上运行一次才算验证过。

## 命令行会话

```bash
# 方式一：显式提交列表，每行一个标识，从旧到新排列（与 Git 导入互斥，不可混用）。
# 可选参数：[--attempt-limit N] [--max-observations N] [--max-steps N]
moon run --target js cmd/faulttrail -- start --sequence ids.txt --session s.session

# 方式二：从本地 Git 仓库只读导入一段 first-parent 区间（两端都包含，与 --sequence 互斥）。
# start 会打印两个端点的完整标识，可直接用于下面的 record。
moon run --target js cmd/faulttrail -- start \
  --repo ../some-repo --from v0 --to v7 --session s.session

# 记录端点、查询建议（支持 --json）、跳过、重试、撤销、查看、重放、导出与帮助
moon run --target js cmd/faulttrail -- record  --session s.session --commit <start-id> --probe passed
moon run --target js cmd/faulttrail -- record  --session s.session --commit <end-id>   --probe failed
moon run --target js cmd/faulttrail -- next    --session s.session
moon run --target js cmd/faulttrail -- next    --session s.session --json
moon run --target js cmd/faulttrail -- record  --session s.session --commit <id> --probe skipped
moon run --target js cmd/faulttrail -- record  --session s.session --commit <id> --probe passed --retry
moon run --target js cmd/faulttrail -- retract --session s.session --observation 2
moon run --target js cmd/faulttrail -- explain --session s.session
moon run --target js cmd/faulttrail -- replay  --session s.session
# 导出到尚不存在的新文件（默认拒绝覆盖已有文件；省略 --out 输出到 stdout）
moon run --target js cmd/faulttrail -- export  --session s.session --out report-new.md
moon run --target js cmd/faulttrail -- help    # 同样支持 --help 与 -h
```

- 提交列表由用户显式给出，一行一个，从旧到新；空行与 `#` 注释被忽略。
- `start` 的 `--sequence` 与 `--repo`/`--from`/`--to` 互斥，不可混用；支持
  `--attempt-limit`、`--max-observations`、`--max-steps` 三个可选上限参数。
- `record --commit` 接受完整标识或**唯一前缀**；前缀命中多个提交时报错，不会猜；
  `--probe` 支持 `passed|failed|build-failed|timed-out|skipped|undetermined`，
  `--retry` 用于显式允许复测。
- Git 导入只读取提交标识与顺序：`--from` 必须位于 `--to` 的 first-parent 链上，
  两端都进入序列（位置 0 与最后一位）；合并提交按一个位置处理，因此结果可能落在
  合并提交上。不读作者、邮箱、提交正文，不运行仓库脚本或测试。
- 区间超长、端点不在主线上、版本无法解析或仓库不可读时直接报错，不创建会话文件。
- 命令不运行测试；`build-failed` 等只记录，不约束边界。
- 会话文件按行存序列、摘要、重试策略、预算与完整事件；格式版本与语义版本不匹配
  一律拒绝，不做静默迁移。
- 保存先写同目录的独占临时文件（唯一名 + `wx`）再替换；失败保留原文件，且不会
  覆盖无关的 `.tmp` 文件。保存前比较磁盘 revision，只能拒绝**已经观察到**的变化，
  不是并发锁；同会话多进程同时写入仍可能丢记录，本轮不支持并发合并。
- 退出码：0 完成（`next` 返回建议或唯一定位；`verify` 全部检查通过）、1 输入/格式/IO/非法操作、
  2 用法、3 信息不足、4 歧义、5 冲突、6 预算耗尽、7 `verify` 内容变化/摘要不匹配/基线重放不一致、
  8 不支持的版本/算法或核验未完成。`explain` 只要会话文件可读即返回 0，状态判断用 `next`。
- `next --json` 输出单行 JSON：`outcome`、`candidates`、`next`、`blocked`、
  冲突的两条记录或预算字段；退出码与文本模式一致，便于脚本读取。
- `export` 生成可分享的脱敏报告：序列、证据表、结果与重放状态，不含会话路径、
  仓库路径或备注。不传 `--out` 时输出到 stdout；指定 `--out` 时采用独占创建，
  默认拒绝覆盖当前会话文件、其他已有文件、链接别名或目录，且不提供覆盖开关。
- 命令包声明 `supported_targets = "js"`：磁盘 CLI 仅支持 JS 后端，Wasm 只覆盖核心与 `seal/`。

## 调查证据封存与核验（本地 0.2.0 开发范围）

> 说明：以下 `seal/` 库、`examples/seal_verify` 及 `seal`/`verify` CLI 属于本地 `0.2.0`
> 开发范围；当前已发布的 Mooncakes `0.1.0` 包尚不包含此功能。既有 `0.1.0` 会话文件无需
> 迁移即可继续读取、重放与封存。

### 封存清单与原会话的区别

- **会话文件（`.session`）**记录调查的原始事件日志，供后续追加、撤销和重放；但只要篡改后的
  记录仍符合单调/重放语法规则，单独的 `replay` 无法证明它与先前封存的调查一致。
- **封存清单（`.seal.json`）**是独立、只读的规范 JSON 清单（`format = "faulttrail-seal"`、
  `format_version = 1`、`canonical_version = 1`、`digest_algorithm = "sha256"`），分别
  保存规范提交序列、调查规则、完整事件日志、结构化定位结论、分区 SHA-256 摘要与总摘要。
- **规范摘要 vs 原始文件哈希**：规范总摘要 `seal_sha256` 仅对逻辑调查内容（UTF-8 无 BOM、
  固定键顺序紧凑 JSON）计算，因此同一份合法会话采用 LF 或 CRLF 换行、或具有不同保存次数
  `revision` 时，其规范 `seal_sha256` 完全一致，且 JS 与 Wasm 双后端逐字节一致。`session_revision`
  与 `raw_session_sha256` 作为独立 `metadata` 记录，不参与 `seal_sha256` 计算。

### 参与绑定与不参与绑定的字段

- **参与绑定（计算进分区摘要与 `seal_sha256`）**：
  - `sequence_sha256`：`canonical_version`、`commit_count`、`fnv1a64_digest`、完整有序 `commits` 列表。
  - `rules_sha256`：`canonical_version`、`semantic_version`、`attempt_limit`、`max_observations`、`max_steps`。
  - `events_sha256`：`canonical_version`、`event_count`、按原顺序排列的全部 `recorded`（含原始 `probe` 类型、完整 `commit`、`attempt`、`may_retry`）与 `retracted` 事件。
  - `outcome_sha256`：`canonical_version` 及六类结构化 `Outcome` 字段（含候选区间、分支收缩区间、阻塞原因、冲突引用、缺失端点、预算详情）。
  - `seal_sha256`：绑定 `format`、`format_version`、`canonical_version`、`digest_algorithm`、`session_format_version`、`semantic_version` 及上述四个分区 SHA-256（**不包含** `seal_sha256` 自身，避免循环自引用）。
- **不参与 `seal_sha256` 计算**：`metadata.session_revision`、`metadata.raw_session_sha256`（仅用于说明文件级保存次数与原始字节差异）；时间、主机名、用户名、仓库绝对路径与环境变量均不写入清单。内存 API 若含非空 `Observation.note` 会被显式拒绝而非静默丢弃。

### 三层可信边界与当前不提供的保证

1. **第一层（文件与封存完整性）**：严格解析清单、校验四个分区摘要与 `seal_sha256`、核对外部
   `--expected-sha256` 锚点（`MATCH` / `MISMATCH` / `NOT_PROVIDED`），并比对当前会话内容。
2. **第二层（重放结论一致性）**：调用真实 `Session::replay` 引擎重算基线证据，核对清单声明的
   `sealed_outcome` 是否与真实重放一致，再对照当前会话结论是否变化。
3. **第三层（证据来源可信边界）**：SHA-256 **不能**证明测试命令确实运行过，也**不能**证明是谁
   提交了观察结果；若攻击者同时替换会话与封存清单并重算内部摘要，仅靠内部自校验无法发现。
   请将 `seal_sha256` 保存在调查目录之外的独立可信位置（如工单、评审记录或只读归档），并在
   `verify` 时通过 `--expected-sha256` 传入。本阶段不含数字签名、密钥管理或可信时间戳。

### CLI 与双后端示例

```bash
# 创建独立封存清单（独占创建，默认拒绝覆盖当前会话或任何已有文件/目录）
moon run --target js cmd/faulttrail -- seal --session s.session --out s.seal.json

# 使用独立保存的外部摘要进行只读核验（支持 --json 输出单行机器可读报告）
moon run --target js cmd/faulttrail -- verify --session s.session --seal s.seal.json --expected-sha256 <64-hex>
moon run --target js cmd/faulttrail -- verify --session s.session --seal s.seal.json --expected-sha256 <64-hex> --json

# 双后端（JS / Wasm）纯 MoonBit 封存与核验对照示例（标准输出逐字节一致）
moon run --target js   examples/seal_verify
moon run --target wasm examples/seal_verify
```

## 矛盾证据与不稳定测试分析（本地 0.2.0 开发范围）

> 说明：以下 `analysis/` 库、`examples/conflict_analysis` 及 `analyze`/`retest` CLI 属于本地
> `0.2.0` 开发范围；当前已发布的 Mooncakes `0.1.0` 尚不包含此功能。旧版封存继续保护其原有规范
> 调查内容，新增分析结果按固定规则版本（`faulttrail-analysis-v1`）从会话只读派生，旧封存不会
> 自动认证新分析报告本身。

- **同提交冲突与观察分布**：沿用原有六类 `Probe` 映射，互斥分类为 `UNOBSERVED`、`GOOD_ONLY`、
  `BAD_ONLY`、`MIXED`、`INCONCLUSIVE_ONLY`；仅当同一提交同时存在有效 `Passed` 与 `Failed` 时
  才标记为同提交直接冲突（表示为已观察到相反结果与不稳定嫌疑，**不**断言已证明测试随机故障，
  亦不使用多数投票或无依据概率）。
- **非单调区段**：按 `Sequence` 顺序提取确定性端点（`GOOD_ONLY` / `BAD_ONLY`），输出 `GOOD_TO_BAD` /
  `BAD_TO_GOOD` 的候选范围 `[i+1, j]` 及区间内未测/非决定性/混合空缺计数，不插值、不压缩为唯一故障点。
- **最小冲突证据**：单边界模型下任何不一致证据集的最小冲突子集基数恒为 `2`（同提交 `i == j` 或
  跨提交倒置 `i < j`）；精确计数采用受检 `Int64` 前缀统计（无需展开 `O(m²)` 证据对），代表证据列表
  有界并显式标记 `witnesses_truncated`。
- **确定性复测建议（`retest`）**：独立于原有 `next`，固定优先级为 `P1`（同提交冲突人工复核）>
  `P2`（跨提交倒置最近边界端点人工复核）> `P3`（最宽转换区间的可测中点），明确区分人工复核与原引擎
  `attempt_limit` 限制，绝不自动执行测试或修改会话。

```bash
# 只读分析（退出码：0 无冲突、5 存在有效冲突、8 不完整/受限、1 输入/IO 错误、2 用法错误）
moon run --target js cmd/faulttrail -- analyze --session s.session
moon run --target js cmd/faulttrail -- analyze --session s.session --json
moon run --target js cmd/faulttrail -- analyze --session s.session --markdown --out analysis.md
moon run --target js cmd/faulttrail -- analyze --session s.session --json     --out analysis.json

# 确定性复测建议（只读；完成退出 0，引擎步数预算耗尽或分析不完整退出 8，输入/IO 错误退出 1，用法错误退出 2）
moon run --target js cmd/faulttrail -- retest  --session s.session
moon run --target js cmd/faulttrail -- retest  --session s.session --json

# 双后端（JS / Wasm）纯 MoonBit 冲突分析与压力示例（标准输出逐字节一致）
moon run --target js   examples/conflict_analysis
moon run --target wasm examples/conflict_analysis
```

## 用法

```moonbit
let ids = ["v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7"]
let sequence = @version.Sequence::from_ids(ids).unwrap()
let session = @session.Session::start(sequence).unwrap()

let _ = session.observe(0, @engine.Passed)   // v0 正常
let _ = session.observe(7, @engine.Failed)   // v7 异常

match session.outcome() {
  @engine.NeedObservation(advice) =>
    println("test v\{advice.index}: good -> \{advice.index + 1}..\{advice.span.hi}")
  _ => ()
}
```

保存与恢复：

```moonbit
let snapshot = session.snapshot()
let resumed = @session.Session::restore(snapshot, sequence).unwrap()
// 候选、终态、下一建议与原会话一致；换一个序列恢复会返回 SequenceMismatch
```

会话只提供只读查询（`candidate_span` / `observations` / `is_active` / `events`），
不把内部引擎交出去；返回的数组都是副本。快照字段私有，只能通过访问器读取，
`restore` 会逐条校验事件日志是否是本引擎可能产生的规范日志。

## 预算与终止

- 序列长度：`Sequence::from_ids(..., max_commits=N)`，在建立索引前检查。
- 证据条数：`Limits::new(max_observations, max_steps)`，记录前检查。
- 计算步数：一次 `outcome()` 调用共享一个预算。"一步"= 检查一个提交位置，或检查
  一条记录（用于冲突引用定位）。边界扫描、候选扫描、歧义解释与冲突定位都计入；
  可测性判断是 O(1)（重试标记在记录/撤销时维护），不另行计数。超限立即返回
  `Budget`，并标明中断的阶段，不返回任何已完成的结论。
- `candidate_span()` 是 O(n) 的只读查询，不受步数预算约束，也不声称完成度。
- 每个提交的可测次数由 `attempt_limit` 决定（默认 1）：已被 skip 的位置不会
  被反复推荐。记录里保留每次尝试，不被覆盖。

预算机制只限制本库的分配与循环，不构成"宿主不会 OOM"的证明。

## 首轮不包含

一般 Git DAG 的归因、工作树执行器、网络抓取、自动修复、flaky 概率保证、
非单调回归识别、CI 发布链。first-parent 下的结果可能落在合并提交上，它不等于
分支内部最初引入问题的提交。

## 浏览器 Wasm 引擎与数据桥接（Phase 4A）

FaultTrail 提供纯本地运行的 MoonBit Wasm 浏览器计算引擎与薄 JS 桥接层，所有会话解析、回归定位、冲突分析、复测建议、规范封存（SHA-256）与篡改核验均由编译后的 `.wasm` 模块在浏览器内存中直接执行，不上传任何用户文件，不包含 JS 业务兜底实现。

### 架构与目录

- `bridge/`：纯 MoonBit 浏览器/CLI 共享协议与操作适配层（支持 JS/Wasm 双端单元测试，与 `cmd/faulttrail` 共享 `outcome_json` 序列化与退出码映射）。
- `cmd/web/`：MoonBit `--target wasm` 外部库入口（`pkgtype(kind: "foreign_library")`），导出 `memory` 与 28 个有界字节暂存/操作函数（零外部导入）。
- `web/`：原生 HTML/CSS/ES Modules 最小功能验证页与薄桥接（`bridge.js`、`app.js`、`index.html`、`styles.css`）及 CLI 生成的合成演示夹具（`web/fixtures/`）。
- `scripts/`：静态构建（`build_web.mjs`）、回环静态服务（`serve_web.mjs`）、真实浏览器 Wasm 与 Node.js CLI 一致性验证（`wasm_cli_parity.mjs`）以及真实浏览器回归（`browser_regression.mjs`）。

### 构建、运行与验证命令

前提条件：已安装 MoonBit RC2 工具链（`moonc v1.0.0-rc2+ca74ebe6d`）、Node.js（>= 22，提供原生 `WebSocket` 与 `fetch`）以及本机 Chrome 或 Edge（可通过 `FAULTTRAIL_BROWSER` 环境变量指定可执行路径）。无需安装任何第三方 npm 依赖。

```bash
# 1. 构建纯静态目录 web/dist/（生成 faulttrail.wasm 与 build-manifest.json）
node scripts/build_web.mjs

# 2. 启动本机回环静态服务（同时支持根路径 / 与子路径 /faulttrail/）
node scripts/serve_web.mjs --port 4173 --base-path /
node scripts/serve_web.mjs --port 4173 --base-path /faulttrail/

# 3. 真实浏览器 Wasm 与 Node.js CLI 逐项一致性及双向封存互操作验证
node scripts/wasm_cli_parity.mjs

# 4. 真实浏览器回归（根路径/子路径加载、Wasm 负向验证、30 项非法/边界输入、100 轮连续压测、异步竞态与重新初始化 Loading 重置）
node scripts/browser_regression.mjs

# 5. Phase 4B 可视化工作台端到端回归（23 项真实 Chrome 交互与 4 桌面视口检查；加 --capture-screenshots 可重拍正式截图）
node scripts/workbench_regression.mjs
```

### 可视化调查工作台（Phase 4B）

静态页面 `web/index.html`（搭配 `web/render_workbench.js`、`web/app.js`、`web/styles.css` 与 `web/bridge.js`）提供面向开发者的纯本地回归调查工作台：

- **提交调查时间轴**：按真实提交顺序展示 `GOOD_ONLY`、`BAD_ONLY`、`MIXED`、`INCONCLUSIVE_ONLY`、`UNOBSERVED` 及已撤回历史观察，支持横向滚动与按提交 ID 跳转。
- **最小冲突证据联动**：展示 `primary_witness`、同提交冲突与跨提交逆序冲突；点击任意冲突自动高亮对应提交与两条原始观察记录（区分 `obs_id`、`event_pos` 与 `commit_index`），并在截断时显式提示。
- **非单调回归分析**：在时间轴下方与独立面板展示状态切换区间（`GOOD_TO_BAD` / `BAD_TO_GOOD`）及证据缺口，不强行压缩为唯一故障提交。
- **复测建议面板**：直接呈现 Wasm 计算的 P1/P2/P3 优先级、原始原因码与中文解释、自动可测边界及 `may_retry` / 观察预算 / 步数预算限制。
- **封存前后对照视图**：左右对比封存基线与当前重放结论（如 `v2 → v1`），展示结构化诊断码与三层可信边界。
- 正式运行截图位于 `docs/screenshots/`（`investigation-conflict.png`、`retest-analysis.png`、`seal-comparison.png`）。

### 浏览器桥接协议与可信边界

- 协议版本：`schema_version = 1`，`bridge_version = "faulttrail-browser-v1"`，保留 CLI 真实退出码 `0..8`（例如合法冲突会话分析返回 `ok=true, exit_code=5`，篡改核验返回 `ok=true, exit_code=7`，原始载荷下载直接输出 Wasm 返回的 UTF-8 字节而不经 JS `JSON.stringify` 重序列化）。
- 延续 Phase 2 三层可信边界：区分文件完整性、重放结论一致性与证据来源可信性；绝不自动将导入清单内的 `seal_sha256` 充当独立预期摘要（未提供时保持 `expected_anchor=NOT_PROVIDED`）。
- 合成演示夹具（`web/fixtures/`）全部由真实 CLI 命令构造，涵盖案例 A（单调定位）、案例 B（同提交与跨提交冲突共存）、案例 C（历史证据篡改 `v2 -> v1`）、案例 D1/D2/D3（`may_retry=false`、`max_steps=1`、`max_observations=2`）与案例 E（故障-恢复-再故障）。

## 作者与 AI 使用

- 项目账号：`WENwenZU`（GitHub 与 Mooncakes）。
- 本轮代码与文档由 AI 编码代理在用户指令下编写，作者与贡献关系以账号为准，
  未构造虚假作者、提交时间或贡献记录。
- 仓库不包含真实姓名、私人邮箱、手机号、主机名、私人 IP、本机绝对路径或凭据；
  示例使用 `v0` 一类合成标识。

## 许可

Apache-2.0，见 `LICENSE`。
