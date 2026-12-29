# Changelog

本文件记录 `WENwenZU/faulttrail` 各版本的真实能力演变。

## 0.2.5（维护版）

- CLI 封存从同一份字节解析会话并计算原文件摘要，避免读取期间修订切换造成混用。并发编辑仍需由调用方协调。
- 在内存中重放清单前也检查版本、算法标记、事件位置及提交与下标的对应关系。可明确匹配的日志若保留撤回编号但改变目标提交，差异报告会标明旧目标、新目标和事件位置。重复观察仍可能需要人工核对。
- 文本与字节入口统一按 UTF-8 字节数执行 4 MiB 会话和 8 MiB 清单限制。受检编码会检查最终清单是否能用 v1 解码器读回，普通编码接口和 v1 格式保持不变。
- 缺少路径值时，CLI 会拒绝误作文件名的当前命令选项。观察、事件或修订号达到上限时，文本和导出报告会说明候选位置无法写入的原因。
- 工作台修正样例清单名、切换状态和加载失败后的摘要清理。再次检查同一会话时，选中位置与详情保持一致。
- 重新选择同一路径的会话或清单时，工作台重新读取内容并清除旧核验结果，避免下载过期报告。
- Git 导入示例直接在带空格的路径下创建样例仓库，核对符号引用和完整提交编号的导入结果，省去额外克隆。
- 浏览器回归遇到无效的 `FAULTTRAIL_BROWSER` 路径会报错，避免误用其他浏览器的结果。

- 提交时间轴优先跳转到完整 ID，输入片段时只跳到唯一匹配项。若匹配多条，会显示数量并保留当前提交和证据高亮。更换会话时清空搜索和提示。
- 复测建议按距离和区间宽度分别分组排序。同优先级、同距离的条目仍按提交顺序排列。建议达到上限时仍会把后续冲突证据合并到已保留的条目。

- 从 Git 导入时，只有成功创建会话才会输出两条记录命令。提示按 POSIX shell 规则引用会话路径，支持空格和单引号。请根据实际观察选择通过或失败。

## 0.2.4（维护版）

- 11 个 CLI 子命令统一拒绝重复选项。重复指定核验摘要、会话或输出路径会返回 2，参数和文件错误写入标准错误流。子命令支持单独使用 `--help`。
- 复测提示区分未测与允许重试的提交。会话达到 10,000 个事件后，追加或撤回会提示已达上限，并保留原文件。
- 工作台重新初始化时清空上一轮的构建摘要与样例列表，避免可选文件加载失败时展示旧信息。封存格式、判定逻辑和退出码含义保持不变。

## 0.2.3（维护版）

- CI、工作台构建和 Pages 部署统一使用 `moonc v1.0.0-rc3+59b6157b9`。序列、引擎、会话和快照使用不透明类型，内部状态继续通过公开方法访问。
- 连续初始化时仅使用最新请求的结果。初始化期间选择文件会在引擎就绪后自动检查当前输入，重置后不会恢复旧输入。
- CLI 帮助和 README 明确区分复测资格、会话追加限制和保存结果。封存 v1、重放规则和退出码保持不变。

## 0.2.2（维护版）

- 当会话已用完事件数或修订号时，CLI 和工作台仍展示候选位置，同时指出无法追加记录的具体原因。原有退出码、封存 v1 和核验规则保持不变。
- 单独导入清单时保留演示会话的来源标记，清除演示摘要。页面初始化期间选择的文件和手动输入的摘要优先于默认样例。
- 封存清单超限时，工作台保留有效会话的下载，并提示观察记录预览不可用。
- 按记录编号直接查询状态。撤回时只更新受影响位置的计数，多条禁止重试的记录分别生效。

## 0.2.1（维护版）

- 核验同时报告事件重排和增删。重复事件可能有多种配对方式，混合重排仅提示受影响区间，仍受差异窗口限制。
- 观察额度耗尽时，`next` 保留原有结论和退出码，明确提示无法追加记录。撤回不会恢复额度。冲突期间工作台提示先人工复核。
- Markdown 分析报告补充观察预算、步数预算和建议截断状态。
- CLI 和工作台在写出或下载前检查编码后的清单大小，超过 8 MiB 时拒绝导出。此检查不限制编码时的峰值内存。
- 读取和重放时检查清单中的序列摘要与提交列表是否一致。保留 v1 格式和外部锚点核验规则。
- 从演示切换到本地会话时清除演示清单和演示锚点，保留手动选择的清单。

## 0.2.0（十二月增量）

> 模块：`WENwenZU/faulttrail` · 文档对应版本：`0.2.0` · 许可证：`Apache-2.0` · 线上演示工作台：<https://wenwenzu.github.io/faulttrail/>

### 工具链、工程规范与 CLI 加固（Phase 1）
- 正式迁移至 MoonBit RC2 工具链（`moonc v1.0.0-rc2+ca74ebe6d`），修复废弃 `derive(...)` 等语法，双后端（JS / Wasm）`moon check --deny-warn` 零警告通过。
- 为报告与清单导出引入排他独占创建（`wx`）及路径别名防覆盖保护，防止导出操作覆盖当前会话、其他会话、已有文件或目录。
- 修复 Markdown 报告动态表格与段落转义，采用统一 ASCII 标点数字实体编码，保留合法特殊标识显示完整性而不改变原始会话与 JSON。
- 补齐 CLI 帮助文本与参数文档一致性（覆盖 `next --json`、`start --repo --from --to`、退出码 `0–8` 等）。

### 确定性规范封存与篡改核验（Phase 2 / 2.1）
- 新增纯 MoonBit 双后端包 `seal/`：实现 `faulttrail-seal` v1（`canonical_version = 1`）确定性规范编码、四分区与总摘要 SHA-256、基线重放一致性核验、细粒度事件差异定位（`SEQUENCE_CHANGED`、`RULES_CHANGED`、`EVENT_MODIFIED`、`EVENT_ADDED`、`EVENT_REMOVED`、`EVENT_REORDERED`、`RETRACTION_CHANGED`、`OUTCOME_CHANGED` 等）以及三层可信边界表达。
- 新增 CLI 命令 `faulttrail seal` 与 `faulttrail verify`（支持 `--expected-sha256` 外部独立可信锚点与 `--json`）。
- 统一内存 API 边界：`verify_session` 与 `create_seal` 均明确拒绝含非空 `Observation.note` 的会话给出完整核验通过结论，且不在诊断输出中泄露备注正文。
- 完整兼容 `0.1.0` 旧版会话格式与重放语义；新增双后端 `examples/seal_verify` 与 36 组封存/篡改批量对照。

### 矛盾证据、非单调分析与复测建议（Phase 3 / 3.1 / 3.2）
- 新增纯 MoonBit 双后端只读分析包 `analysis/`（`faulttrail-analysis-v1`）：统计逐提交六类 `Probe` 分布与互斥分类（`UNOBSERVED`、`GOOD_ONLY`、`BAD_ONLY`、`MIXED`、`INCONCLUSIVE_ONLY`），识别 `GOOD_TO_BAD` / `BAD_TO_GOOD` 非单调区段与证据缺口，计算最小基数（cardinality = 2）冲突证据对与确定性主证据。
- 实现确定性 P1/P2/P3 复测建议（独立于原 `next` 二分选点）：完整遵循 `may_retry=false`、`attempt_limit`、`max_observations`（按含撤回在内的历史记录总数计）与 `max_steps` 预算阻断，P2 端点计算独立于展示列表 `witness_limit` 截断。
- 新增 CLI 命令 `faulttrail analyze`（支持 `--json` / `--markdown` / `--out`）与 `faulttrail retest`（支持 `--json`），以及双后端 `examples/conflict_analysis`。
- 新增独立暴力参考模型（`crosscheck/`），通过 3,905 组全状态空间穷举（含 780 组子集验证）、120 组冲突扩展、140 组分层复测交叉验证与 10,000 条观察（25,000,000 对）压力测试。

### 浏览器 Wasm 引擎与可视化调查工作台（Phase 4A / 4B）
- 新增纯 MoonBit 共享协议包 `bridge/` 与 `--target wasm` 外部库入口 `cmd/web/`（零外部导入，导出 `memory` 与 28 个有界字节暂存/操作函数），与 CLI 共享 `outcome_json` 序列化。
- 新增原生 HTML/CSS/ES Modules 浏览器薄桥接（`web/bridge.js`）与纯本地可视化调查工作台（`web/index.html`、`web/render_workbench.js`、`web/app.js`、`web/styles.css`），涵盖提交调查时间轴、最小冲突证据双记录联动、非单调区段、复测建议与封存前后对照五大模块，内置 7 组真实 CLI 生成的合成演示夹具。
- 新增零第三方 npm 依赖的构建、回环静态服务与真实 Chrome CDP 自动化验证脚本（`scripts/build_web.mjs`、`serve_web.mjs`、`wasm_cli_parity.mjs`、`browser_regression.mjs`、`workbench_regression.mjs`），验证 50 项 Wasm/CLI 一致性、双向封存互操作、30 项非法/边界输入、100 轮压测、异步竞态与 6 组精确核验矩阵。

## 0.1.0（历史已发布基线，提交 `fa12873`）

- 线性提交序列 `version/`（顺序绑定、去重校验、FNV-1a 64 摘要）。
- 单调回归定位引擎 `engine/`（`Passed`/`Failed`/`BuildFailed`/`TimedOut`/`Skipped`/`Undetermined` 映射、候选区间收缩、二分选点、六类 `Outcome`、步数/观察数/尝试次数预算）。
- 追加式调查会话 `session/` 与磁盘格式 `sessionfile/`（事件日志、撤销 `retract` 保留历史、快照与严格重放校验）。
- 只读 Git `first-parent` 区间导入 `gitimport/` 与 `gitio/`。
- Node.js 磁盘 CLI `cmd/faulttrail/`（`start`、`record`、`retract`、`next`、`explain`、`replay`、`export`）。
- 独立穷举参考模型 `reference/`、交叉验证测试 `crosscheck/` 以及 `examples/first_parent`、`examples/git_import`。
