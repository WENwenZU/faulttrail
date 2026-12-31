# FaultTrail

[![CI](https://github.com/WENwenZU/faulttrail/actions/workflows/check.yml/badge.svg)](https://github.com/WENwenZU/faulttrail/actions/workflows/check.yml)

基于线性提交序列（如 `git log --first-parent`）的可重放回归定位、规范证据封存、矛盾观察分析与纯本地浏览器 Wasm 调查工作台。

- **GitHub 仓库**：<https://github.com/WENwenZU/faulttrail>
- **托管 CI（GitHub Actions）**：<https://github.com/WENwenZU/faulttrail/actions>
- **在线演示工作台（GitHub Pages）**：<https://wenwenzu.github.io/faulttrail/>
- **工作台录像**：[同一次提交出现相反结果，如何复核并撤回错误记录](https://raw.githubusercontent.com/WENwenZU/faulttrail/main/.github/demo/faulttrail-0.2.3-zh.mp4)（0.2.3，1 分 23 秒，MP4，中文合成旁白与图解） · [字幕](https://github.com/WENwenZU/faulttrail/blob/main/.github/demo/faulttrail-0.2.3-zh.srt)
- **Mooncakes 模块**：`WENwenZU/faulttrail`（文档对应版本 `0.2.11`）
- **许可证**：Apache-2.0

0.2.11 在工作台标明当前会话的写入限制。切换到失效的样例或遇到加载错误时，页面会清除上次的核验结果并暂停下载。判定规则、CLI 退出码与 v1 封存格式保持不变。详见[更新记录](CHANGELOG.md)。

---

## 先看一次核验结果

在[在线工作台](https://wenwenzu.github.io/faulttrail/)选择案例 C，点击“核验封存”。原结论为 `v2`，修改一条观察后变为 `v1`，核验结果应为 `CHANGED_OR_MISMATCH`。核验能发现记录变化，无法证明原始测试确实执行过。

本版构建使用 MoonBit RC3 和 Node.js 24.21.0。网页构建脚本会检查 `moonc v1.0.0-rc3+59b6157b9`。下方历史对照表中的 RC2 对应 0.2.0。

## 为什么需要 FaultTrail

传统单调二分定位（如 `git bisect`）假设提交历史上只存在唯一一个 `Good → Bad` 切换点。在实际排障中，调查经常遇到三类棘手问题，FaultTrail 旨在直接给出可追溯、可复核的结构化答案：

1. **哪两条观察证据导致单一回归结论无法成立？**
   当同一提交先后出现 `Passed` 与 `Failed`，或较早提交 `Failed` 而较晚提交 `Passed` 时，FaultTrail 不做多数投票，也不以最后一次结果覆盖历史，而是定位基数为 2 的**最小冲突证据对**并精确指向原始观察 ID 与事件位置。
2. **下一步应该复测哪些提交，为什么？**
   在存在矛盾、非单调切换或未测空缺时，FaultTrail 按确定性规则生成 **P1（同提交冲突）/ P2（跨提交逆序端点）/ P3（切换区间中点）复测建议**，同时严格遵循 `may_retry=false`、`attempt_limit`、`max_observations` 与 `max_steps` 预算边界，清晰区分“允许引擎自动继续”与“仅建议人工复核”。
3. **历史证据被修改后，定位结论发生了什么变化？**
   普通会话重放只能校验格式合法，无法发现有人把某条 `passed` 改成 `failed` 后使定位从 `v2` 漂移到 `v1`。FaultTrail 提供确定性**规范封存（SHA-256）与三层核验**，对照封存基线与当前会话，精确指出被修改的观察编号、字段与定位结论变化。

---

## 0.1.0 已有基础与 0.2.0 十二月增量对照

| 能力维度 | 0.1.0 历史基础（基线 `fa12873`） | 0.2.0 十二月增量 | 对应入口 / 证据 |
| :--- | :--- | :--- | :--- |
| 工具链与检查 | `moonc 0.10.18` | 迁移至 `moonc v1.0.0-rc2+ca74ebe6d`，JS/Wasm `--deny-warn` 零警告 | `.github/workflows/check.yml` |
| 线性回归定位 | `version/`、`engine/`、`session/`、`sessionfile/`、`gitimport/`、`gitio/` | 完整保留 0.1.0 判定语义、退出码与旧会话读取重放兼容 | `crosscheck/`、`examples/first_parent` |
| CLI 安全与文档 | `start`/`record`/`retract`/`next`/`explain`/`replay`/`export` | 报告/清单导出独占创建防覆盖、Markdown ASCII 标点安全转义、帮助对齐 | `cmd/faulttrail/` |
| 证据封存与核验 | 仅 FNV-1a 序列绑定与重放合法性检查 | 新增 `seal/`：规范 JSON 编码、分区/总 SHA-256、细粒度差异与外部锚点三层核验 | `faulttrail seal` / `verify`、`examples/seal_verify` |
| 矛盾与非单调分析 | 仅返回首组 `Conflict` 终态 | 新增 `analysis/`：六类 Probe 分布、非单调区段、最小冲突证据、P1/P2/P3 复测建议 | `faulttrail analyze` / `retest`、`examples/conflict_analysis` |
| 独立参考验证 | 1..4 提交定位参考模型 | 新增分析与复测独立参考模型：3,905 组穷举（含 780 子集）、140 组分层复测、10,000 条压测 | `crosscheck/analysis_crosscheck_wbtest.mbt`、`retest_crosscheck_wbtest.mbt` |
| 浏览器 Wasm 工作台 | 无 | 新增 `bridge/`、`cmd/web/`（零导入 `.wasm`）与 `web/` 纯本地可视化工作台、50 项 Wasm/CLI 一致性与真实 Chrome 回归 | `scripts/build_web.mjs`、`wasm_cli_parity.mjs`、`workbench_regression.mjs` |

> **实现边界说明**：核心算法、会话编解码、封存核验、冲突分析与浏览器桥接协议全部由 **MoonBit** 编写（支持 JS 与 Wasm 双后端）；命令行文件系统封装、静态网页工作台及自动化回归脚本使用原生 **HTML / CSS / JavaScript / Node.js**，不依赖 React/Vue 等前端框架，亦不依赖外部 CDN 或第三方 npm 包。

---

## 调查工作台截图与本地预览

以下三张截图均由真实 Chrome 浏览器运行本地构建产物（`web/dist/faulttrail.wasm`）直接采集，展示内容均为 CLI 生成的合成演示数据：

### 1. 同提交与跨提交最小冲突证据联动（案例 B）
![同提交与跨提交最小冲突证据联动](docs/screenshots/investigation-conflict.png)

### 2. 非单调区段与确定性复测建议（案例 E）
![非单调区段与确定性复测建议](docs/screenshots/retest-analysis.png)

### 3. 历史证据篡改前后对照与三层核验边界（案例 C：`v2 → v1`）
![历史证据篡改前后对照与三层核验边界](docs/screenshots/seal-comparison.png)

本地构建并打开工作台（纯本机回环监听，不上传任何用户文件）：

```bash
node scripts/build_web.mjs
node scripts/serve_web.mjs --port 4173 --base-path /
# 或模拟 GitHub Pages 子路径部署：
# node scripts/serve_web.mjs --port 4173 --base-path /faulttrail/
```

---

## 最小可复现示例（CLI）

运行 `faulttrail <子命令> --help` 可查看用法。同一个选项只能传一次，重复指定文件、核验摘要或开关会在读写前退出（码 2）。参数和文件错误写入标准错误流。使用 JSON 模式时，先检查退出码，再解析标准输出。核验发现差异时仍会输出结构化报告（码 7）。

序列文件按从旧到新排列，最多 10,000 个不重复的提交 ID，每行一个。ID 使用可打印 ASCII（0x21 至 0x7E），不裁剪空白。空行和以 # 开头的行会跳过，纯空格行会报错。Git 导入包含首尾两个端点，二者必须指向不同提交。

每个位置的 `--attempt-limit` 只统计仍有效的非确定观察。允许重试时，建议会标为 `retry-eligible`。会话文件最多保留 10,000 条事件，撤回也占一条。达到上限后不能追加记录或撤回，已有会话仍可读取。

在源码根目录用 Bash 运行整个代码块。首次构建需要获取依赖。示例在临时目录生成会话，随后验证正常记录、冲突和已变更记录。第 6、7 步会分别检查预期的退出码 5 和 7。

```bash
set -euo pipefail

moon build --target js
CLI="_build/js/debug/build/cmd/faulttrail/faulttrail.js"
DEMO_DIR="$(mktemp -d)"
trap 'rm -rf -- "$DEMO_DIR"' EXIT

# 1. 创建独立临时提交序列
printf "v0\nv1\nv2\n" > "$DEMO_DIR/seq.txt"

# 2. 启动会话并记录观察（#0 v0 passed, #1 v2 failed, #2 v1 passed）
node "$CLI" start --sequence "$DEMO_DIR/seq.txt" --session "$DEMO_DIR/a.session"
node "$CLI" record --session "$DEMO_DIR/a.session" --commit v0 --probe passed
node "$CLI" record --session "$DEMO_DIR/a.session" --commit v2 --probe failed
node "$CLI" record --session "$DEMO_DIR/a.session" --commit v1 --probe passed

# 3. 正常单调定位（预期 exit 0 -> Located v2）
node "$CLI" next --session "$DEMO_DIR/a.session" --json

# 4. 生成规范封存清单（预期 exit 0，seal_sha256 为 83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090）
node "$CLI" seal --session "$DEMO_DIR/a.session" --out "$DEMO_DIR/a.seal.json"

# 5. 使用独立摘要核验原会话（预期 exit 0 -> VERIFIED / MATCH）
node "$CLI" verify \
  --session "$DEMO_DIR/a.session" \
  --seal "$DEMO_DIR/a.seal.json" \
  --expected-sha256 83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090 \
  --json

# 6. 对内置冲突样例执行矛盾分析（预期业务退出码 5 -> 发现冲突）与复测建议（预期 exit 0）
set +e
node "$CLI" analyze --session web/fixtures/case_b_conflict.session --json
rc=$?
set -e
test "$rc" -eq 5

node "$CLI" retest --session web/fixtures/case_b_conflict.session --json

# 7. 用案例 A 原封存与原摘要核验被修改的案例 C（预期业务退出码 7 -> CHANGED_OR_MISMATCH, v2 -> v1）
set +e
node "$CLI" verify \
  --session web/fixtures/case_c_tampered.session \
  --seal web/fixtures/case_a_located.seal.json \
  --expected-sha256 83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090 \
  --json
rc=$?
set -e
test "$rc" -eq 7
```

---

## 库与 CLI 使用方法

### 运行环境支持范围

| 组件 | JS（Node.js） | Wasm（`--target wasm`） | 浏览器（静态 Wasm） | 说明 |
| :--- | :---: | :---: | :---: | :--- |
| 核心库（`version`、`engine`、`session`、`sessionfile`、`gitimport`、`seal`、`analysis`、`bridge`） | 支持 | 支持 | 通过 `cmd/web` 支持 | 纯 MoonBit，无文件系统与 DOM 依赖 |
| 磁盘 CLI（`cmd/faulttrail`）与 Git 只读导入（`gitio`） | 支持 | 不支持 | 不适用 | 依赖 `node:fs` 与 `node:child_process`，已声明 `supported_targets = "js"` |
| 浏览器工作台（`cmd/web` + `web/`） | 不适用 | 编译目标 | 支持 | 纯本地内存处理，不上传用户文件 |

### CLI 退出码契约

| 退出码 | 语义 |
| :---: | :--- |
| `0` | 命令正常完成；`next` 返回建议或已定位；`verify` 全部检查通过；`analyze` 无有效冲突；`retest` 完整完成 |
| `1` | 输入、读取、格式、防覆盖拒绝、非法 UTF-8 或损坏清单错误 |
| `2` | 命令行参数用法错误或非法 `--expected-sha256` 格式 |
| `3` | `next`：端点证据不足（`Insufficient`） |
| `4` | `next`：候选区间歧义且无合法可测点（`Ambiguous`） |
| `5` | `next` / `analyze`：存在有效证据冲突（`Conflict`） |
| `6` | 引擎返回 `Budget`，或 `record` 已耗尽观察预算。候选位置仍可计算时，`next` 的退出码和写入限制见下文 |
| `7` | `verify`：内容变化、摘要不匹配或重放结论不一致（`CHANGED_OR_MISMATCH`） |
| `8` | `verify` / `analyze` / `retest`：不支持的版本/算法或分析/核验未完成（`UNSUPPORTED_OR_INCOMPLETE`） |

### MoonBit 库调用示例

```moonbit
let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
let s = @session.Session::start(seq).unwrap()
let _ = s.observe(0, @engine.Passed).unwrap()
let _ = s.observe(2, @engine.Failed).unwrap()
let _ = s.observe(1, @engine.Passed).unwrap()

// 1. 定位结论
let outcome = s.outcome() // Located(v2 @ 2)
// 2. 只读矛盾分析与复测建议
let analysis = @analysis.analyze_session(s)
// 3. 确定性规范封存与核验
let manifest = @seal.create_seal(s).unwrap()
let encoded = @seal.encode_manifest_bytes(manifest)
let decoded = @seal.decode_manifest_bytes(encoded).unwrap()
let report = @seal.verify_session(decoded, s, expected_sha256=Some(manifest.digests.seal_sha256))
```

> 运行 `moon add WENwenZU/faulttrail@0.2.11`，或在 `moon.mod` 中声明 `"WENwenZU/faulttrail@0.2.11"`。

---

## 封存与核验可信边界及适用范围

1. **线性提交序列前提**：本工具面向线性提交序列（例如 `git log --first-parent`），不处理一般 Git DAG 多分支归因；合并提交在主线上视作单个位置。
2. **矛盾与非单调的谨慎表述**：同一提交同时出现 `Passed` 与 `Failed` 仅说明已观察到相反结果并存在不稳定测试嫌疑，不能单独证明测试非确定性或归因到具体根因；非单调场景下可能不存在单一合法回归边界，候选区间不等同于已证明的唯一故障提交。
3. **确定性复测建议**：P1/P2/P3 复测建议基于显式确定性规则生成，不使用统计概率或黑盒打分；受限项明确标记为人工复核，绝不自动执行外部测试命令。
4. **规范封存三层可信边界**：
   - **第一层（完整性）**：验证清单结构、四分区摘要（`sequence_sha256`、`rules_sha256`、`events_sha256`、`outcome_sha256`）、总摘要（`seal_sha256`）及外部预期摘要（`MATCH` / `MISMATCH` / `NOT_PROVIDED`）。总摘要本身不参与自身计算；`revision` 与 `raw_session_sha256` 位于独立 `metadata` 区域，因此同一合法会话仅更改 LF/CRLF 时，规范 `seal_sha256` 保持一致而 `raw_session_sha256` 反映原始字节差异。
   - **第二层（重放一致性）**：使用真实判定引擎重新计算基线与当前会话结论，检验声明结论与重放结论是否一致及是否发生结论漂移。
   - **第三层（来源可信性）**：SHA-256 无法证明原始测试确实执行过，也无法证明记录创建者身份。若攻击者同时替换会话和封存清单并重算内部摘要，仅靠内部自校验无法识别；**必须将 `seal_sha256` 独立保存于外部可信位置**，核验时通过 `--expected-sha256`（或工作台输入框）传入。
5. **非空 `Observation.note` 支持边界**：当前规范封存协议（`format_version = 1`, `canonical_version = 1`）以磁盘可持久化字段为依据；对通过内存 API 附加非空 `Observation.note` 的会话，`create_seal` 与 `verify_session` 均明确拒绝给出完整封存/核验通过结论，且不在诊断信息中泄露备注正文。
6. **本地隐私**：浏览器工作台通过本地加载的 `faulttrail.wasm` 在内存中计算，不向任何外部服务器上传会话、清单或报告，不接入第三方分析或遥测脚本。

---

## 读取结果与切换会话

- 文件路径与当前子命令的选项同名时，请显式写出相对路径，例如 `./--session` 和 `./--json`。路径缺失时，CLI 遇到该命令的选项或帮助标志会返回退出码 2。提交标识仍可使用这些字面值。
- 当候选位置可计算，但观察、事件或修订号已达上限时，`export` 和 `next` 的文本输出会标注 `candidate only`，列出无法继续写入的原因。
- `retest` 和 `analyze` 中的 `auto=true`（JSON 为 `engine_auto_testable=true`）只表示该位置符合引擎的重试条件。追加前请检查 `next --json` 是否返回 `can_record=false`，并处理 `record` 的实际退出码。
- 工作台还在加载引擎时也可选择会话。引擎就绪后会检查最后一次选择的文件。点击重置会取消待检查的输入。
- 工作台只读取选取时的文件内容。修改本地会话或清单后，请重新选择该文件，即使路径相同也会重新读取。加载期间旧核验结果和下载会失效，当前文件名请看选择框旁的状态提示。
- 用 Tab 进入提交序列或状态切换区间。每组只停一次，左右方向键移动焦点，Home 和 End 跳到首尾，按 Enter 或空格才选择。再次检查会话时，时间轴会让选中的提交保持可见。
- 在冲突证据或复测建议下展开“原始引擎说明”可查看原文，不会改变选中的提交。加载外部清单或编辑预期摘要时，已展开的说明会保持打开。

- 当引擎仍能给出候选位置时，`next --json` 保留 `need-observation` 和退出码 0。如果无法继续追加，它会返回 `can_record=false`，并将下列命中的限制标为 `true`。观察额度用尽对应 `observation_budget_exhausted`，事件达到 10,000 条对应 `event_limit_reached`，修订号达到 1,000,000,000 对应 `revision_limit_reached`。撤回会新增事件，也不会返还观察额度。
- 未标出上述限制时，写入仍需通过 4 MiB 会话大小和文件状态检查。存在冲突时请先人工复核，即使某个位置仍符合尝试次数限制。
- 复测建议的 `engine_auto_testable` 只表明单个位置的引擎资格。操作摘要和建议卡会先提示会话冲突或写入限制。即使单个位置符合条件，修订号到达上限后也不能追加记录。
- **会话写入限制**　工作台从当前会话的 `inspect` 结果读取观察额度、事件数和修订号限制。即使引擎因步数用尽或不可重试而无法给出下一项，下一步摘要和复测建议区仍会显示命中的写入限制。存在冲突时先提示人工复核，并另列写入原因。原始命令行输出和封存格式保持不变。
- **本地工作台启动与样例**　引擎就绪后才能计算，读取到可用索引后才能选择样例。索引混有缺字段或重名的条目时，只显示完整、唯一的条目。索引全部无效时仍可导入本地文件。切到空选项或样例加载失败后，应重新选择有效会话并核验，再下载。构建静态站点时索引错误会直接中止构建。
- Markdown 分析报告与 JSON 一样列出观察预算、步数预算的耗尽状态和 `suggestions_truncated`。默认最多显示 32 条建议，第 33 条触发截断提示。
- CLI 和工作台按最终 UTF-8 清单字节数（含末尾换行）检查 8 MiB 上限。超限时不导出清单，工作台的观察记录预览会提示原因，仍可下载原始有效会话。读取 v1 清单时还会核对 `sequence.fnv1a64_digest` 与提交序列是否一致。
- 库调用方如需保存清单，请用 `encode_manifest_checked`。它会按 v1 文件规则回读本次导出的文本。内存会话可独立重放，例如超过 10,000 条事件后仍可核对内存证据，但无法导出为 v1 文件。
- 已提供外部摘要时，如果清单无法解码，工作台会提示“清单未解码，无法比较”。此时 v1 核验 JSON 仍保留 `expected_anchor="MISMATCH"`，但 `manifest_valid=false` 且 `recomputed_seal_sha256=null`，不能据此认定摘要不同。未提供摘要时仍显示 `NOT_PROVIDED`。
- 清单可解码时，外部摘要须同时与清单声明值和基线重算值一致。如果只与重算值一致，核验仍返回 `MISMATCH`。当前会话也能解码时，v1 报告中 `expected_sha256` 行的两个值相同，声明值的差异见 `seal_sha256` 行。当前会话无法解码时，差异表只列出会话错误，仍可在封存基线栏对照声明值与重算值。
- 单独更换核验清单会清除演示摘要，保留当前会话来源和手动输入的摘要。页面显示“合成演示样例”时，参与核验的会话仍来自内置样例。
- 核验时，重排伴随增删可能改变同一编号指向的观察。重复事件可能有多种配对方式，请对照事件顺序和撤回对象。导入本地会话会清除演示清单和演示摘要，保留手动选择的清单与手动填写的摘要。
- 如果日志仅重排，或一侧事件能按原顺序全部匹配另一侧，同一撤回编号可能改指另一提交。例如在开头插入 c 的观察后，撤回 #0 可能从撤回 a 的观察变为撤回 c 的观察。两个目标提交在任一日志中都没有重复观察时，完整核验会额外给出 `RETRACTION_CHANGED`，字段为 `target_commit`。
- 去掉相同的首尾事件后，若两侧剩余事件数不同且均非零，合计超过 256 条就不再逐项匹配。差异报告另有 256 条明细上限。超出任一限制时，`verify` 返回 8 和 `diff_truncated=true`，请对照原日志核查撤回对象。

## 测试与工程复现方法

构建与测试使用 MoonBit RC3（`moonc v1.0.0-rc3+59b6157b9`）、Node.js（推荐 `24.21.0`，>= 22）和 Chrome 或 Edge。无需 `npm install`。可用 `FAULTTRAIL_BROWSER` 指定浏览器可执行文件。指定路径无效时回归脚本会报错，留空时才自动查找浏览器。

```bash
# 1. 工具链、格式、接口快照与双后端严格检查
moon version --all && moonc -v
moon info && git diff --exit-code
moon fmt --check
moon check --target js --deny-warn
moon check --target wasm --deny-warn

# 2. 双后端构建与全量测试（含 3905 穷举、140 分层复测、10000 条压测与 36 组封存验证）
moon build --target js
moon build --target wasm
moon build --target wasm --release
moon test --target js
moon test --target wasm

# 3. 公开示例与双端原始字节一致性
moon run --target js examples/first_parent
moon run --target js examples/git_import
moon run --target js examples/seal_verify
moon run --target wasm examples/seal_verify
moon run --target js examples/conflict_analysis
moon run --target wasm examples/conflict_analysis

# 4. 静态工作台构建与全套真实浏览器自动化回归
node scripts/build_web.mjs
node scripts/wasm_cli_parity.mjs
node scripts/browser_regression.mjs
node scripts/workbench_regression.mjs
node scripts/readme_smoke.mjs
```

---

## 版本变化、作者与许可

- 完整版本变更记录见 [CHANGELOG.md](CHANGELOG.md)。
- 维护者与提交账号：`WENwenZU`（GitHub 与 Mooncakes）。本轮代码、测试与文档由 AI 编码代理在用户指令下完成并经本地干净克隆复跑验证；演示和测试使用合成数据，不包含真实调查会话、个人联系方式或登录凭据。
- 许可证：Apache-2.0，详见 [LICENSE](LICENSE)。
