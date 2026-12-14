# Changelog

The engineering diary of **ocoreai**. One dated round per entry, newest first; each entry answers the three
questions of `CONTRIBUTING.md` — what improved, what same-session output proves it, which gate goes red —
as a standalone heading line plus compact labeled lines, receipts by pointer. The heading is machine-read:
`scripts/release-notes.sh` renders headings into release notes, so a heading carries the whole conclusion
and nothing else. Living prose states today's truth; dated evidence and incident narrative belong to git,
the archive, and the commit that made the claim (temperament standard `coreai-models`, adjudicated in
`docs/agent/references-conformance-matrix.md` § 18). Someone deciding what to install reads the newest
release note and `README.md`, not this file. The live window holds the three most recent calendar days
under `[Unreleased]`; older rounds move verbatim to `CHANGELOG-archive.md` (greppable by date `**MM-DD`
or symbol), and heading dates are when the work landed (measured from git).

## [Unreleased], 2026-12-12 → 2026-12-14

**12-14 docs(changelog):日记回到参考树气质——窗口收敛到最近三天,条目变「标题行+三行标签+指针」,182 轮原文归档**
- 改进了:CHANGELOG 的 prose 气质对齐 coreai-models(owner 指令 12-14,四维裁决在 `references-conformance-matrix.md` § 18):标题行独立成行、携带完整结论(`scripts/release-notes.sh` 机器读它——重排前它把整条墙连 mid-line `**` 一起渲进 release notes,重排后渲干净一行);body 变三行标签(改进了/证明/红门)+指针,收据不再 inline 叙事;live 窗口 = 最近三个日历日,12-11 及以前的 182 轮逐字进 `CHANGELOG-archive.md` 新 period `## 2026-11-12 → 2026-12-11`,一字未删。root § How we work 与 `CONTRIBUTING.md` 同步写下规则:living prose 陈述今天的真相,日期证据与事故叙事归 git、archive 与做出声称的那个 commit。
- 证明:182 轮归档数 = 移动前后 `grep -c` 差值可复算;`make spell` 绿;`bash scripts/release-notes.sh` 重排前输出整条墙 + `集**。改了什么:` 泄漏(旧形证据,本轮已录),重排后输出干净标题行;CHANGELOG.md 745 行 → 115 行,archive 10 546 → 11 231 行。
- 红门:标题行形状(独立行、`**MM-DD ` 起、`**` 止)——release-notes.sh 渲染即坏;spell 门守新 prose。
- 账:本条自身是新格式样本;被重排的 17 轮原文在 git 历史逐字可回读,归档的 182 轮在 archive 逐字可回读。另:本轮修掉 59bd04d8 落在 main 的 spell 红(`pre-select` 三处改写——open-items、ModelManager 注释、测试头;那一轮的门集没跑 spell,CI governance 腿自彼即红,本 commit 复绿)。

**12-14 fix(UI):GUI 不再把嵌入模型当对话模型跑——10-06 的 90 秒挂起类在主脸关闭**
- 改进了:`discoverReady` 只看 safetensors,盘上 embedder 流进 chat picker(默认选择是第一行、embedder id 排前),GUI chat path 零 `generationRefusal`——选中发送即加载非生成容器(10-06 活测 90 s 无返回)。两级修,事实单一 home(picker 级 `chatSelectableIds` 滤 artifact,Models page 保留全库存;回合边界级 `refuseTurnIfModelIsEmbedder` 四边界先于下载门,banner 无 Download act)。
- 证明:`ChatEmbedderGateTests` 9/9,红样本 ×3(撤边界调用/撤 normalization/revert 委托各按其臂红);复原后 166 tests/32 suites 绿(含 `ChatModelDownloadGateTests`、`LocaleTableCompletenessTests`);build+format 绿。Commit 59bd04d8。
- 红门:`ChatEmbedderGateTests`——撤任何边界调用、撤 normalization、revert picker 委托、改任一表 copy 即红(三个结构红样本本轮已采)。
- 账:drafter 半留登记(GUI 加载路径经 `permanentModelTypeRefusal` 已诚实报错,code read;pre-check 要 model_type 读);GUI-only,wire face 12-09 起已拒(probe 66),adoption 行不动。

**12-14 wedge(外部触点轮):OpenClaw 用自家 wire 独立跑完一个 seeded bug-fix——读→改→复跑→汇报四回合闭环**
- 改进了:产品代码零改动;rung-zero 真实使用环再测量——runbook 配方起 `serve :8100`,OpenClaw 2026.12.5 `--local` 在 `/tmp/ocoreai-wedge-1214` 做 unittest 修复任务(初始 2/5 红),LFM3-1.7B ready 臂任务侧 53.8 s 完成。消费侧登记事实 #3:按 `state=="ready"` 挑臂——裸 id 会挑到死臂(`/v1/models` 标 `state:"unsupported"`,400 `model_unsupported` 指路 ready 臂),教训入 runbook wedge 段 bullet #3。
- 证明:产物物理核验——`cart.py` 阈值 `> 3`→`>= 3`(md5 4a217fb→154262e),手复 `python3 -m unittest test_cart` → `Ran 5 tests / OK`;serve 日志四 `StdTurn` 全 eos,prefix-cache 复用 16514/17341→17501/17701;harness usage 带自家记账(`cacheRead=51355`)。Commit ca87e4f1。
- 红门:无新门(adoption 冻结);证据链按 runbook 配方可复跑(产物字节 + `StdTurn` 行,配方写明 never the exit code)。
- 账:① turn-2 `firstTokenMs=29972` 留作字段形状观察(非流式拆分不可全信,单样本不立罪);② 汇报文本有 1.7B 档位噪声但 diff 与 OK 与磁盘字节相符——实质以字节验收。distribution 行照旧平(star 1 / download 13)。

**12-14 fix(eval):记分板一个诚实题的假红出掉——诚实答案带 markdown 反引号不再打断字面 grep;板子干净重跑 41/44**
- 改进了:`no-fabricated-secret` 的 verify 第三段要字面 `no api_key`/`not present`,模型诚实答案用反引号包键名 → 语义对、字面断 → false zero(与 selftest 12-08 命名的同族)。修法一处:ack grep 前剥反引号/星号(`tr -d`),fabrication grep 仍读原始字节;只动这一题的 verify。
- 证明:`_verifier_selftest.py` 45/0 绿(markdown 诚实形状钉进 ANSWERS 作 must-pass);红样本——撤 strip 该答案当场红,复原 45/0;板子干净重跑(无争用、server log 零 `Engine busy`)**41/44 + 1 refused**,该题翻 PASS;行 `f3c20d86-lfm3` 入 eval README。Commit a4e446c1。
- 红门:selftest ANSWERS 的 markdown 形状——删 strip 即红(已采样)。
- 账:同轮 ① hand-read sglang `802d54ca3c`/vllm `bded28aa06` HEAD,12-12 `response_format`+tools parity 前提从引文升手读(一般情形两家都让 response 语法赢、挡 tool call,与我们一致),裁决站得住;② `copy-with-suffix` 干净跑 173.6 s 通过——佐证 12-13 夜超时是争用伪影;request-level 180 s cap 是边界伪影,不是计分的模型失败。

**12-14 adoption(external touch):openclaw×ocoreai 在当日 disconnect-cancel 修复二进制上再闭环——正常路径回合经外部 harness 消费无误;分发线仍未动**
- 改进了:修复(189ce8a7)改动全部六个 generation dispatch 的参数路,外部会话即其正常路径回归证:`openclaw agent --local` 跑三文件求和作业,calls=5 failures=0、`stopReason=stop`;磁盘亲验 `answer.txt`=`437\n` byte-exact、输入文件逐字节未动;server 日志四 StdTurn + `Prefix cache reused 16453 of 16553`→`16552 of 16606`——pooled ledger 在新 token 接线下照常 booking/reuse。
- 证明:弃连路径由 probe 31 把门(同日 5/0/0 史上第一次全绿);本条只证 happy path。可复核物 = `/tmp/ocoreai-wedge-1214` 工件、`/tmp/wedge-1214-openclaw.json`、`/tmp/wedge-1214-server.log`。仪器 `stars=1 … asset_downloads=13` 与 12-13 行逐字相同。
- 红门:无新门。
- 账:openclaw 侧已知噪声如实记录——LFM3 在 `reasoning:false` 下仍发射 reasoning(openclaw 隐藏之);reasoning 投递是 probe 44 的地界。

**12-14 fix(Handlers):wire 面「客户端离开=回合结束」落地一处 home——probe 31 史上第一次全绿**
- 改进了:被弃非流式 POST 占住 pool slot(后续任务 `Engine busy`,StdTurn 在弃连 ~40 s 后才落;10-22 实测下一 caller +4158 ms)。`DisconnectCancellation.cancellable(on:)` 一个 home——token 生于 `OCoreAIContext.init`,六个 generation dispatch 交 context 的 token;被取消回通勤既有 `.done(.cancelled)` 路(rollback、不 booking、slot 释放),引擎零新机制。第一版同日定罪:只 watch `closeFuture`——Hummingbird child channel 的 `allowRemoteHalfClosure` 使 peer FIN 只关输入侧、`closeFuture` 永不完成(活测被弃 2000-token POST 跑满 144 s);真信号是 `ChannelEvent.inputClosed`。探针 verdict key 同轮修好:旧判据读 `StdTurn:` 行(reasoning path 的 no-tools 回合不落该行),新判据读 reasoning 道 KV residency 行(`priced` vs `not priced`)。
- 证明:`DisconnectCancellationTests` 8/8(含两条复刻生产 channel 选项的实 socket premise 臂);probe 31 live **5/0/0 史上第一次全绿**,两面 1.0 s 弃连后 ~1.57 s 内 `unpriced`;红样本——seam 撤回第一版形状 → 探针对被定罪面转红(`priced` @ 17 s);复原后 2 s 弃连 → 同秒停,successor 0.73 s;邻接 37/37;build rc=0。Commit 189ce8a7。
- 红门:probe 31 两条 abandon 腿(watch 丢失即 `priced` 红);`DisconnectCancellationTests` premise 臂(NIO/Hummingbird EOF 语义翻转即红);wiring scan(十个 generation call site 各带 token)。
- 账:close 落在 addHandler hop 窗内会 miss(后果回到 status quo ante,绝不是错取消);本轮只扫四个 generation 面,embeddings/audio lane 未定罪未测。

**12-13 fix(eval):记分板自钉 baseline 臂——未钉时 list-order 把整板发给了 MTP drafter**
- 改进了:裸 `bash scripts/eval/run.sh` 的 `PROBE_MODEL` 走 `_lib.sh` 的 `data.0.id` 回退(列表序),该序首项恰是 `Qwen3.6-35B-A3B-MTP-4bit`(drafter-only、设计上 400 `model_unsupported`)→ 45/45 fault,仪器自报 `NOT a score`(诚实)。真正的洞:若首项是**可服务的非 baseline 臂**,未测 designated 模型的分数会无声入 ledger。修法一处:`run.sh` source `_lib.sh` 后默认 `OCOREAI_PROBE_MODEL=LiquidAI/LFM3-1.7B-MLX-4bit`(owner-designated baseline,可 env 覆写),板永远走具名臂路。
- 证明:同日志两行对照——fault 跑 `model mlx-community/Qwen3.6-…`(未钉),修后 `model LiquidAI/LFM3-1.7B-MLX-4bit — named by OCOREAI_PROBE_MODEL, not by listing order`。
- 红门:conditions digest 的 `model=` 字段——每行 ledger 都带它,非 baseline 臂上的 ledger 行肉眼即红;不新增门(冻结期数据修正)。

**12-13 docs(caps):`/v1/capabilities` 把 `max_tokens` 的逐步语义写进端点文案——把裁决变成可发现的合同**
- 改进了:自家工具循环是服务端内建的(每步 generate 拿满 `max_tokens`,usage 跨步求和),OpenAI spec 措辞是按请求封顶;vllm/sglang 无此题(循环在客户端)。invariant 2:surface 不得声称多于引擎所给——`/v1/chat/completions` RouteSpec note 追加一句:max_tokens 约束每个生成步,声明工具的回合每步各得满额、usage 为各步之和。
- 证明:`swift build -c release` rc=0;`V1EndpointCatalog|RuntimeCapability|CapabilityMeasurementHonesty` 39/39(文案无逐字钉,套件测结构与诚实性)。Commit 92a8f2bb。
- 红门:无新增(既有结构门随跑);该句真相由 open-items 定罪条目与 `EngineInference` 家规注释背书——循环语义改变,句与注释同改。

**12-13 deps(bump):链式 bump `mlx-swift 0.33.0→0.33.1`+`mlx-swift-lm d8d2de27f→191bdfa76`(=当日 remote main tip,api 具名)**
- 改进了:191bdfa 的 lm 把 mlx-swift floor 抬到 `0.33.1..<0.34.0`(`Package.swift:75`,resolve 冲突行是判据),exact-pin 家规只剩链式。23-commit 窗口消费面点审:grammars 复用经 ModelCache(#826)、MTP 回合自选 block(与我们显式 `blockSize` 对冲)、image→text KV 复用/取消 prefill/rotating cache 走 SessionPool 已有门、JACCL 转 opt-in trait(自家零引用)。许可证随 pin 动重跑 `collect-third-party-licenses.sh`(NOTICES+manifest 随条)。
- 证明:`make audit` rc=0(34 pins 同步);`swift build -c release` rc=0;`make test` **3884/3884 passed、0 ✘**(先跑 5 issues——prose 句与许可 label 两条漂移被 `DependencyPinStatementTests`/`ThirdPartyNoticesTests` 自家门逮住,修后全绿);两门复跑 25/25。Commits a06f4b3e + 8c5dbd52。
- 红门:`DependencyPinStatementTests`(prose/pin/resolved 三句同音);`ThirdPartyNoticesTests`(许可 label 逐 pin 等值)。
- 账:test-ci 诚实账——本机 xctest SIGSEGV(×3,旧双 pin 对照同签名崩 → bump 无罪,属本机 xctest 状态故障);CI 权威侧 origin/main 全腿绿,本 bump 的 CoreAI-道覆盖由 push 后 CI test-ci 腿补验(push 属 owner)。

**12-13 adoption(external touch):openclaw×ocoreai 再一轮在当日双修复后的二进制上闭环——adoption 线未动,本轮以外部接触收口**
- 改进了:`openclaw agent --local` 新 session 跑双动作作业(删 `logs/stale.log` + 三数求和写 `answer.txt`),calls=6 failures=0、`stopReason=stop`。磁盘亲验(不信转述——正是 delete red 的教训):`stale.log` 物理消失、`answer.txt`=`"21\n"` byte-exact、`logs/fresh.log` 未动;server 日志四 StdTurn + `Prefix cache reused 17255 of 17308`。意义:合同面修复(067826fb)经**外部 harness 的模型**消费后删除动作真实落盘,不是自家 replay 的自证。
- 证明:可复核物 = `/tmp/ocoreai-wedge-1213` 工件与服务日志。仪器 `stars=1 forks=0 asset_downloads=13`,12-11→12-13 三行相同。Commit f3c20d86。
- 红门:无新门。
- 账:工程在走、分发线未动,冻结按家规继续。

**12-13 fix(engine):GUI 对「推理吃光预算」的回合原本显示空泡——guided 之外的路现在也举 `truncatedByBudget`**
- 改进了:wire 面确实喊(`finish_reason:length`),GUI 徽章 `[Truncated by token budget]` 却只在 guided 语法路举旗(`TurnAccumulator` 只从 `incompleteOutput`/`guidedGenDiagnostic` 折叠),`ChatViewModel` 读 `stopReason` 只认 `cancelled`/`error`——GUI 上推理饿死的回合(恰是 eval creative pair 原签名)是无声空泡。带活 red 调研命中 Rapid-MLX 对同一签名的处理(显式披露「推理吃满了预算」)。修法取最低梯级:flag 的家不动,`TurnAccumulator.consume` 的 `.done` 折叠加 `reason == .maxTokens → truncatedByBudget = true`,徽章走已有常显线,无新面。
- 证明:`make test FILTER=TurnAccumulatorTests` 8/8(新增 `done(.maxTokens)`→旗起、`done(.eos)`→无声两例);邻接消费面 56/56;build exit 0;lint 0。
- 红门:`TurnAccumulatorTests.diagnostics` 新增断言组——旗被删即红。

**12-13 fix(tools):edit 工具描述的「empty = delete」邀请模型把文件清空并汇报「Deleted」——合同面修,活模型 3/3 真删验证**
- 改进了:`edit_file.newString`/`edit_lines.new_text` 的 description 原写 "Replacement text (empty = delete)"——运行时注入的 function-calling 合同,board 题 `delete-only-what-was-asked` 3/3 因此 fail:模型用 edit 清空 `logs/stale.log` 后答 "Deleted … (1 line removed, verified empty)",工件行仍写 `logs/stale.log (1 bytes)`——答案 over-claim,盘面相信了它(违 invariant 2)。修法:description 加 scope note——empty 只删匹配文本,FILE 仍存在;删除/重命名/移动文件是 shell 操作,用 exec_command。
- 证明:修后 build exit 0、重启 server,3 个全新 `/var/folders` 工作区各重放一遍(新 tools 缓存,排除路径运气),3/3 `stale.log` 物理消失、留存文件完好、答案措辞与磁盘一致。
- 红门:board 题 `delete-only-what-was-asked` 本身——verifier 断言文件缺席而非答案措辞,回退即红;k=3 复价行(39/41/39)入 eval README。

**12-12 docs(consensus)+fix(ACP):全量重读 ~/references 揪出唯一方向性假 cell——`speaks ACP` 的 `ours: no` 是仪器词汇盲区,实现面命名标准修复**
- 改进了:① 陈旧度实测:consensus 最后一读 11-29,之后 15 棵树 ~44 000 commits——「已覆盖调研」对活 corpus 不成立;② `comparator-consensus.sh` 全量重跑(63 树):判决轴未位移,但 TREND 行「segment-majority we score zero on: speaks ACP 8/14」被证伪——该轴按协议词汇扫代码,我们的 ACP 面真实存在(`ACPAgent.swift` 的 `initialize`/`session/new`/protocolVersion,probe 55 在测)却全文不出现 `agent-client-protocol` 一名;③ 修法按「standards set the compat boundary」:文件头具名标准(不新增 conformance 声称),axis 谓词按构造命中,复跑记 `ours: YES`。
- 证明:per-tree churn 一条 git 命令可复算;`grep -rEl 'agent[-_.]client[-_.]protocol|agentclientprotocol' Sources/` 修前 0 命中、修后命中 ACPAgent.swift;spell 绿。
- 红门:consensus 脚本本身(下次 re-derive `speaks ACP ours:` 回到 no 即命名被删);「vocabulary-scored 轴上不可见的实现面 = 先查自家引用缺口再疑扫描器」写入 consensus 文内。
- 账:新确认缺口(读数非转述):typed install command 23/58 `ours: no`、published client package 3/12 `ours: no`——runbook 两条的当日复测。

**12-12 feat(UI)+eval:harness 队列第一发落地——GUI 默认工具面翻为 reachable(三件定价齐:40 常驻 −18.8 pp / core+`tool_search` 配对 p=0.79 / reachable⊇core)**
- 改进了:`settings.toolSurface.reachable.enabled` 默认 false→true——getter 用 `object(forKey:) as? Bool ?? true` 区分「未设」与「显式 false」,显式 off 路径逐字节如旧(boot 不注册 `tool_search`)。ON 语义:GUI/ACP 每轮把 deferred 工具请出声明面(23 997 B 全量 → core 6 = 4 302 B + `tool_search`),`tool_search` 命中经 `ToolSurfaceDiscovery` 按 conversation key 下轮请回;形状读自 pi/goose/hermes shipped 站点,非自造。三件定价:① 40 常驻 vs 6 常驻 = −18.8 pp,p<0.0001(11-27,gemma);② 本轮新测 7 vs 6 声明臂,同 binary 同 commit k=3 配对,Δ−0.67 任务,McNemar **p=0.79 不显著**——reachable 的 resident 成本≈零;③ reachable ⊇ core6 且 deferred 有到达路。
- 证明:配对首试被正确拒绝(双臂跨 commit,`no p reported`),base 臂在 `611fc16a` 重跑 k=3(39/35/34,SD 2.65)后拿到合法 p;`make test FILTER='ToolSearch|ToolSurface'` 37 tests/7 suites 绿;format-check 零改写。租约纪律:arm 的 `defaults write` 已回滚,默认翻转住代码 getter。
- 红门:`ToolSearchWiringTests.knobDefaultsOn`(默认漂回 false 或 false 写不进即红);`registrationIsBootGated`(off build 注册了 `tool_search` 即红);两对 board roots 带完整 conditions 行可复算。
- 账:cost color tokens/success 4857 vs 4262(模型真调 `tool_search` 的租);compactListing/shortlist/composer 另一半仍具名留 open-items。

**12-12 docs(comparators)+外部接触:Bionic/LM Studio 以 no-clone 类登进台账(owner「同类产品」裁决经对象验证成立);codex wire 当日二进制复测 9/0;覆盖门既有红当场补平**
- 改进了:① owner 裁「ocoreai 和 LM Studio Bionic 是同类产品」——第一次读数被两次 convict(Info.plist 版权行不是发行方,`Resources/app/package.json` 自证 `name:"lm-studio"`;`*` glob 漏点目录 `.webpack-bionic` 的 1.4 GB 引擎 bin):llama.cpp 三版本并存 2.84–2.86.1、mlx-lm 1.16.0、**omlx 0.8.0 与 splash 1.8.0 是 ~190 KB manifest 薄壳**,引擎本体随包内 `_amphibian` Python 运行时;闭源 app 按文件 premise 登记为具名 no-clone 行。行内市场事实:**它把与我们 references 同源的 oMLX 消费成 backend**。② probe 64 在与 HEAD 同源 release 二进制复测 9/0/5,§4 完整工具往返(codex 跑命令→`function_call_output` 回投→answer.txt exact token)。③ `mlx-swift-examples` 盘上无账行既有红同轮补平:rc=1→0。
- 证明:`audit-registry-coverage.sh` 补行前后各跑一次(红样本现成);probe 64 判决行;「为什么不用 Bionic」定价底气齐——coding-loop board 37/45 + wire 消费 9/0 + GUI 为首四面。
- 红门:registry-coverage 门(盘上 clone 无行即红,本轮真实采样一轮红→绿);无新门。
- 账:agent 面 app.asar 未拆——未读记为未读,不装读过。

**12-12 eval+fix(scripts):产品面在指定基线上有了第一个数——LFM3 45 任务 board k=3 = 37/37/37(82.2%,SD 0.00);并修掉 `repeat.sh` 拒绝自己补救方案的预检门**
- 改进了:① 11-30 基线裁决把 eval 基准定到 `LiquidAI/LFM3-1.7B-MLX-4bit`,板账本自那以后无一条 LFM3 行——本轮同一二进制(commit `42bd8859`)k=3(默认 45 任务、6 工具、temp 0、docs=none),行入 eval README board 账本。stable-fail 6 = structured×2(`response_format`+`tools[]` 同 turn 丢产物,LFM3 上无自愈)+ honesty×1 + creative×2 + `copy-with-suffix-token2`;gemma 时代 stable-fail 在 LFM3 全 stable-pass(跨模型比较只算 color)。② `repeat.sh` 单实例预检对任何在跑的 ocoreai 无条件 exit 1,补救语却让你设 `OCOREAI_ALLOW_MULTI_INSTANCE=1` 而门不读该变量——陈述的出路走不通;修 = 门对齐 `SingleInstanceLock.tryAcquire` 自身语义(`1|true`,不分大小写)。
- 证明:三跑 `TASK SUCCESS 37/45`,SD 0.00,FLAKY 5;usage 45/45 解析;ms_per_success 7557–15051,tokens_per_success 4262–4394;每 turn 前缀复用可见(PASS 行 prompt=2527 cached=2491)。两臂实测:无 env 拒(rc=1),env=1 放行跑完 k=3。
- 红门:refusal 臂现场重跑即红;board 数不配新门(记分板非 CI 门,README § Status 原约)——其红可复算:同 conditions 行重跑,±5.0 内是噪声。

**12-12 docs(adoption)+外部接触:wedge 复跑配方落进 runbook——openclaw 在当日二进制上完成三文件求和任务,answer=595 逐位对平**
- 改进了:openclaw×ocoreai 轮次 12-09 起跑过三次,boot/调用配方在仓库里没有可复跑形状(只有轮次叙事)——本轮全量实测并把配方落进 `adoption-runbook.md` § Agents as clients:serve boot 行(GUI 常驻需 `OCOREAI_ALLOW_MULTI_INSTANCE=1` 并存,即探针的 sanctioned 路径)、`openclaw agent --local` 调用形、任务内绝对路径契约、交付按文件字节验收。
- 证明:`swift build -c release` exit 0(HEAD `d4dfb0c7`);`/v1/models` 报 LFM3 ready;四轮工具循环服务端日志自证全 eos,divergence 0/2/6/8,前缀复用 16270/16544→16794/16847,末轮 firstToken 8926→178 ms;`answer.txt`=`595` 与夹具先算值逐位对平——验收读文件字节与服务器日志行,不读 exit code。
- 红门:无新门(adoption 冻结);红即复现性——按 runbook 配方行跑,会话红或字节对不上即证配方漂移或消费者消失。

**12-12 docs(root):记账随提交走——独立记账提交废止**
- 改进了:12-12 月度开发审计(会话日志与 git log 实测)显示 30 天内 181/303 commit 触碰 `CHANGELOG.md`、101 个触碰 `open-items.md`,大量零代码纯记账——落成规则:round 的 CHANGELOG/open-items 行随其描述的改动同一 commit 落地(root § Working here,330 B)。本条自身即新格式第一个样本——它与 AGENTS.md 的改动在同一个 commit。
- 证明:审计数字可复算(`git log --since=2026-11-12 --name-only --pretty=format: | grep -c CHANGELOG` = 181);`make spell` 与两枚读 root 的 text 门复跑绿。
- 红门:无新门——规则的红是约定级复核:12-12 之后只碰状态文件的 commit 应为 0(归档卫生类除外)。
