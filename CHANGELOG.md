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

## [Unreleased], 2026-12-13 → 2027-01-01

**01-02 fix(gui): preserve durable transcripts across model switches**
- 改进了:`SessionCompressor.forkSession` 与 `SQLiteStore.copyTranscript` 在模型切换时以事务复制完整持久化消息、元数据和 FTS 记录；GUI 只在 fork 成功后绑定新 session，失败时保留原绑定并显示错误。来源 session 不被修改，工作区与外部客户端 key 不继承。
- 证明:红样把 fork 改回“只创建空 session”，`modelSwitchCopiesDurableHistory` 的新 session 返回 `[]` 并失败；修复后定向测试 → 8 tests / 2 suites passed，完整 `make test` → 3954 tests / 701 suites passed；`make format-check` 和 `make spell` 通过。
- 红门:`SessionForkTests` 覆盖 57 条消息（超过 50 条 hot window）、reasoning/tool call/truncated/interrupted、元数据与 FTS；失败回滚用例覆盖 fork 抛错后原 session/model binding 不改变。
- 限制:这是 SQLite 与 ChatState 确定性验证，未进行真实 GUI AX 或真实模型流式切换；在途 turn 的 late-write drain 尚未证明，残余风险和关闭条件记录在 `docs/agent/open-items.md`。

**01-02 fix(ui): tab switches preserve the active turn**
- 改进了:`ChatView.onDisappear` 只清理键盘监控，不再调用 `chatState.stop()`；`AppState.shutdown` 在应用/窗口关闭时显式取消当前 turn，标签切换不再中断推理、TTS 或待审批。
- 证明:相关 UI/session 套件 → 32 tests / 5 suites passed；完整 `make test` → 3950 tests / 700 suites passed（第二次全量运行）；`make format-check` 通过。
- 红门:新增 `UIFocusDisciplineTests.viewDisappearanceDoesNotCancelInference`；标签消失重新调用 stop 或应用关闭失去 stop，对应断言变红。
- 限制:这是生命周期接线与 deterministic 测试，未进行真实 GUI 流式切换/AX 实测，不声称其他 GUI 问题已修复；首次全量运行曾出现 1 个全局 workspace/flaky 失败，单独复跑通过，未改动该无关用例。

**01-02 fix(headless): drain semantic indexing before MLX teardown**
- 改进了:`SemanticSearch` 拥有并 drain 后台索引任务，`EmbeddingService` 在 shutdown 后拒绝新加载并等待已接受的加载；非流式 `persistConversation` 由请求自身 await，消除外层 detached task。
- 证明:相同 scripted fixture 的 5 轮 parent/current 交替复现中，parent exits 为 `-11/-5/-5/-5/-11`，current 为 `0/0/0/0/0`，且 current 的 embedding 都先于 shutdown complete；最终 `make test` → 3949 tests / 700 suites passed，`make format-check` 和 Release build 通过。证据见 `docs/agent/refactor/lifecycle-890720c7.md` 及两份原始 JSON。
- 红门:新增 shutdown 用例必须在 accepted load 释放前不能返回；detached-persistence 扫描在 HEAD 源码上 red-sample，当前源码通过；删除 task 所有权或 drain 会让对应路径失去验证。
- 限制:这是 scripted headless correctness 修复，不是性能优化；30 秒 timeout catch、并发 wire embedding、GUI/AX 和 CoreAI lane 未本轮验证，不声称内存、启动或 200% 速度目标达成。

**01-02 fix(harness): keep each ACP turn on its own workspace**
- 改进了:`InferenceRequest`/`InferenceOptions` 将可选 `workspaceDirectory` 传过 DirectInferenceClient、MessageBuilder 和 EngineInference，ACP 的 `runTurn` 提供当前 session 的 cwd；`ToolRegistry.call` 在整个调用（含安全钩子）内安装 task-local 覆盖，并发 session 不再继承全局 cwd，nil 仍保留原有 GUI/wire 回退。
- 证明:修前显式 `/tmp/session-a` 被全局 `/tmp/global-b` 覆盖；修后 `ToolWorkspaceIsolationTests` → 2 tests / 1 suite passed，相关工具/ACP/message 套件 → 111 tests / 28 suites passed，完整 `make test` → 3947 tests / 700 suites passed;`make format-check` 和 `swift build` 通过。
- 红门:显式 workspace 必须覆盖变化后的全局值；并发调用必须各自保留自己的 cwd；默认调用必须仍读全局回退；删除传播或 task-local 包装会让对应测试变红。
- 限制:这是确定性 seam 测试，未进行真实 ACP subprocess、多 session live 工具调用或真实模型验证；ACP session/new/load 对其他 lane 的全局 anchor 行为未改变。

**01-02 fix(acp): accept baseline resource_link prompt blocks**
- 改进了:`ACPPromptBlock` 解码 `resource_link` 的 `uri`/`name`/`title`，`renderPromptBlocks` 将其转换为明确的 `[title/name](uri)` 文本引用，不再拒绝 ACP v1 baseline 内容；缺少必填标识时按名称拒绝，embedded text 行为不变。
- 证明:修前用例复现为 `resource_link` 被拒绝；修后 `make test FILTER=ACPPromptContentTests` → 4 tests / 1 suite passed，`make test FILTER=ACP` → 40 tests / 12 suites passed，完整 `make test` → 3944 tests / 699 suites passed;`make format-check` 通过。
- 红门:合法 link 必须保留名称和 URI；missing uri/name 必须被拒绝；embedded text 必须保持原格式；删除转换分支会让对应测试变红。
- 限制:link 是文本引用，不自动读取本地文件或发起网络请求；binary embedded resource 的既有拒绝行为未本轮扩展，也没有进行真实 ACP subprocess live 验证。

**01-02 fix(ui): steer durable admission precedes execution**
- 改进了:`ChatState.submitSteer` 捕获会话身份并等待 SQLite 写入成功后，才追加 transcript 并进入 `SteerQueue`；失败保留 composer 并显示本地化错误，写入期间的会话切换和并发提交不会写入其他会话或重复入队。
- 证明:修前故障注入用例复现为 `accepted=true`、1 条气泡、1 条队列；修后 `make test FILTER=ChatStateSteerDurabilityTests` → 4 tests / 1 suite passed，完整 `make test` → 3940 tests / 698 suites passed;`swift build` 和 `make format-check` 通过。
- 红门:失败写入必须是零气泡/零队列；成功写入必须先于 enqueue；binding change 和 in-flight second submission 分别覆盖；删除 await 或会话身份捕获会使对应测试变红。
- 限制:这是确定性 seam 测试，未进行真实 GUI/AX 或真实模型 live 验证；普通 chat 的既有持久化行为未在本轮扩展。

**01-02 fix(headless): make the shutdown ceiling safe for a detached thread**
- 改进了:`HeadlessRuntime.shutdownCeilingSeconds` 标为 `nonisolated static let`，detached watchdog 不再捕获 MainActor-isolated static property，35 秒上限行为不变。
- 证明:`make test FILTER='HeadlessServeModeTests'` → 7 tests / 1 suite passed，包含 `@Sendable` closure 的编译期隔离检查；release 构建通过且该 actor 警告消失；scripted headless wire probe → 55 passed, 0 failed，正常 SIGTERM 关闭完成。
- 红门:若常量退回 MainActor 隔离，`@Sendable` closure 测试目标会无法编译；probe 覆盖启动、wire 和正常关闭路径。
- 限制:没有等待 35 秒强制退出 watchdog 本身，只验证正常关闭路径，不声称覆盖所有停机故障。

**01-02 fix(ui): serialize model parameter auto-save**
- 改进了:`ModelParamsView` 取消并串行交接 pending auto-save task，保存每次编辑的快照；Reset/Save 先排空 pending 任务，编辑器消失时等待 pending 保存完成，避免旧任务覆盖新操作。
- 证明:`make test FILTER='ModelParamsAutoSaveTests'` → 4 tests / 1 suite passed，覆盖 rapid edits、in-flight ordering、non-cancelling drain 和 drain 期间新编辑；相关 UI/session/toast 套件 → 71 tests / 7 suites passed。
- 红门:快速编辑测试要求只保留最新快照，in-flight 测试要求后保存等待先保存，drain 测试要求不取消 pending 保存且在新编辑期间保持顺序；删除取消、链式交接或 drain 会使对应测试变红。
- 限制:这些是确定性 seam 测试，仍需 live GUI 验证；不声称所有 engine-pool 交错都已证明，也不声称性能提升。

**01-02 fix(ui): keep toast bookkeeping out of observable state**
- 改进了:`AppState` 的 toast dismissal delay、task 和 generation 标为 `@ObservationIgnored`，只有真正的 toast presentation 状态触发观察者，task 调度/取消不再产生内部状态无效化。
- 证明:相关 UI、session isolation 和 toast 套件 → 67 tests / 6 suites passed;`swift build -c release` 通过;`make format-check` 通过。
- 红门:现有 toast 竞态测试继续覆盖旧定时器和回调等待行为；本次不声称未测量的 UI 或推理提速。

**01-02 docs(bench): compare real LFM3 parent and toast-fix builds**
- 改进了:补充 `docs/agent/refactor/real-ab-b43ad935.json`，以相同 LFM3 checkpoint、固定提示词和共享 metallib 交替运行父提交与 toast 修复构建两轮。
- 证明:两-arm 均为 `engineBackend=mlx`、`tokenizerBackend=real`，全部请求 HTTP 200且流式内容一致；两轮中位数非流式 222.514→242.229 ms（+8.86%）、流式 TTFT 148.945→149.661 ms（+0.48%）、流式总延迟 325.031→326.564 ms（+0.47%）。
- 红门:artifact 保留两个 binary 的 SHA-256、每轮逐次样本、usage、RSS 和 backend；非 200、warmup 后 backend 为 `unloaded` 或流式内容不一致会失败。
- 限制:仅两轮、headless、无 tools，不能宣称 UI 改动导致回归，也不能宣称性能优化或 200% 目标达成；需更多轮次复测。

**01-02 docs(bench): record a real LFM3 checkpoint baseline**
- 改进了:补充 `docs/agent/refactor/real-baseline-b43ad935.json`，用本地 `LiquidAI/LFM3-1.7B-MLX-4bit`、固定提示词、温度 0、无 tools 和独立 session 测三次非流式与三次流式请求。
- 证明: warmup 后 `engineBackend=mlx`、`tokenizerBackend=real`；全部 HTTP 200，内容均为 `OK`，usage 为 670/18；非流式中位数 308.534 ms、流式 TTFT 中位数 150.520 ms、流式中位数 327.121 ms，最终 RSS 1,206,992 KiB。
- 红门:artifact 记录了模型路径、二进制、宿主、条件、逐次样本和 correctness；warmup 后后端仍为 `unloaded`、非 200 或流式内容不一致会使本次测量失败。
- 限制:这是单构建、headless、无 tools 的基线，不是 A/B 优化成绩；不声称内存、启动或 200% 速度目标达成。

**01-01 fix(ui): an older channel-shift timer cannot clear a newer toast**
- 改进了:`AppState.onThermalPressureEvent` 使用可取消的 dismissal task 和 generation 校验，旧定时器不会清掉新 toast，事件回调也不再等待 3 秒休眠。
- 证明:`make test FILTER='AppStateChannelShiftToastTests'` → 2 tests / 1 suite passed；相关 UI 套件 → 30 tests / 4 suites passed;`make format-check` 通过。
- 红门:旧实现下的旧计时器清新 toast 与回调等待休眠会被新增回归测试覆盖；删除 generation 校验或 task 取消会让测试变红。
- 限制:本轮仅完成这次并发修复及基线盘点，未验证内存、启动或真实模型吞吐量目标，也不声称完成 UI 重构。

**01-01 test(probes): cover collision hand-back on Chat and Anthropic**
- 改进了:新增 `scripts/probes/67-wire-collision-handoff.sh`，用真实 ready checkpoint 分别验证 Chat 和 Anthropic 的冲突工具 hand-back、caller schema、结构化调用和 finish/stop reason，并检查服务器执行及 unpublished verdict。
- 证明:35B 实测两面均返回 caller-facing `exec_command` 调用，`routes=2 server_tools=0 unpublished=0`；probe → 7 passed, 0 failed, 7 measured, 0 known-open。
- 红门:probe 会在任一面回到本地 registry、丢失 `cmd`、错误 finish/stop reason 或产生 unpublished verdict 时变红；模型未产出 forced call 默认记为 model-quality NOTE，`OCOREAI_REQUIRE_COLLISION_HANDOFF=1` 可把它变成硬门。

**12-31 fix(wire): external tool collisions hand back to the caller**
- 改进了:`InferenceOptions.callerOwnsDeclaredTools` 只在 Chat、Responses、Anthropic 外部 wire 及其 count 路由开启；原生 `DirectInferenceClient` 保持 registry-owned 默认。冲突名称现在使用 caller 的 schema 并 hand-back，不会在服务器 registry 中绕过 caller 的 sandbox 执行。
- 证明:固定 seed 的 35B A/B 中，execute-on-collision 为 `calls=0 outputs=0 server_tools=2 unpublished=1`，hand-back 为 `calls=2 outputs=2 paired=2 token_outputs=1 server_tools=0 unpublished=0`，artifact 均正确。scoped 实现的正式 probe 64 同样为 `10 passed, 0 failed, 6 measured, 0 known-open`；相关测试 57 tests / 7 suites，完整测试 3929 tests / 695 suites，`make format-check` 通过。
- 红门:新增 collision schema/ownership、count 路由和 native 默认测试；probe 64 要求按 `call_id` 配对且结果包含 seed，并把未发布 tool verdict 视为 wire round-trip 不通过，而不是用 artifact 成功掩盖。
- 限制:该轮只有 Responses 做了独立 live codex collision 验证；后续 probe 67 已补齐 Chat 和 Anthropic 的实测覆盖。

**12-31 fix(tools): codex-colliding exec schemas use router argument names**
- 改进了:`exec_command` 对外声明 `cmd`/`workdir`/`timeout_ms`，`write_stdin` 对外声明 `session_id`/`chars`/`yield_time_ms`；解码边界同时接受旧 `command`/`cwd`/`timeoutSeconds` 和 `sessionId`/`data`/`yieldMs`，不改变 collision ownership。
- 证明:旧 rollout 红样有 7 个 call/7 个 output，5 个 `exec_command` 缺 `cmd`、5 个配对 parse-error，仅 1 个配对输出含种子值；修后 `ExecCommand|ExecSessions|ToolSpecFullRegistry` → 53 tests / 11 suites passed。
- 红门:schema assertions 锁定 router 字段名和 required 子集，canonical/legacy 执行测试与 `timeout_ms` 换算测试会在任一字段退回或 aliases 被删除时变红。

**12-31 fix(probes): codex harness probe separates artifact delivery from wire round-trip**
- 改进了:`scripts/probes/64-codex-harness-wire.sh` 读取 rollout JSONL，按 `call_id` 配对 `function_call`/`function_call_output`，要求配对结果包含种子值；同时报告 rollout 文件/调用数、schema incompatible calls、server-side tool 数和 `tool_results_unpublished`，artifact 成功不再被误报为完整 wire round-trip。
- 证明:最终 35B live run 的 `answer.txt` 精确对上、codex exit 0、1 次 `[responses]` assembly；rollout 文件 1 但 `calls=0 outputs=0`，服务器记录 2 次 server-side `exec_command` 和 `tool_results_unpublished=1`。Probe → 9 passed, 0 failed, 6 measured, 1 known-open。
- 红门:旧 rollout 的 5 个缺 `cmd` 调用是红样；probe 会拒绝 schema incompatible call、invalid JSONL 或未配对/无种子值的输出才能声称 round-trip。`bash -n` 和最终 live probe 均已运行。
- 限制:该轮 final rollout 没有 caller-facing call，不能把 `bad_exec=0` 当作 live schema 证明；当时 owner 的 collision policy 和 verdict 字段仍开放，临时 hand-back A/B 未证明修复，已完整撤销。后续 scoped fix 见上一条。

**12-31 fix(wire): chat 与 Responses 的未知 role 都在边界拒绝，合法 developer 与大小写角色保持可用**
- 改进了:`ChatCompletionRequest.validatedMessages()` 和 `ResponsesWire.validateMessageRoles()` 在各自的 handler 边界校验 role，共享 `Message.validatedRole` / `normalizedRole`；只接受 `system/developer/user/assistant/tool`（不区分大小写并归一化）。chat 返回精确的 `messages[N].role`，Responses 保留原始 `input[N].role` 和原值；`developer` 仍走 instruction channel，不引入新的后端默认角色。
- 证明:修前 scripted live 复现 chat 和 Responses 的 `oracle`、空 role 均为 200；修后显式 `/v1/chat/completions`、自动 `/v1` 和 `/v1/responses` 均为 400，`developer` 与大写合法 role 控制为 200。`ChatMessageRoleTests` → 3 tests / 1 suite passed；相关 regression → 85 tests / 17 suites passed；`scripts/probes/37-scripted-engine-wire.sh` → 55 passed, 0 failed；`swift build -c release`、`make format-check` 和完整 `make test` → 3925 tests / 695 suites passed。
- 限制:未运行真实 checkpoint、GUI/AX 或 macOS 27 CoreAI 路径；之前一次 `PerRequestMetricsTests` 时序 flake 在最终完整复跑中未复现。
- 红门:`ChatMessageRoleTests` 锁定角色集合、大小写归一化、payload 保留、chat/Responses 精确错误索引和原值；probe 37 会在任一面的未知 role 再次返回 200 或合法 role 被拒时变红。

**12-29 feat(gui): 按模型实测推理强度选项**
- 改进了:composer 与 Models 参数页共享 `ReasoningEffortTemplateProbe`，通过渲染 checkpoint 自己的 chat template，仅显示可区分且成功渲染的档位，并从无 kwarg 渲染推断唯一原生默认值；unknown、ignored、alias 与歧义默认不展示错误选项。模型菜单的“默认”改为“配置的默认模型”，nil 仍表示跟随模型默认。
- 证明:`make test FILTER='ReasoningEffort|PerModelSettings|SettingsStore|ModelManager|ChatStateModelSwitchTests|ChatStateSessionTests|UIFocusDisciplineTests|Locale'` → 126 tests / 25 suites passed；`make test-clt` → 3743 tests / 664 suites passed；`swift build`、`make format-check`、`make app` passed。隔离 bundle preload 成功，Gemma 实测 `templateIgnores`；模型切换代码的受控 A→B→A（间隔 2 秒）为 `PICK_OK`，最终 AX 显示 A。
- 限制:立即连续重选时驱动器菜单尚未就绪（`PICK_ABSENT`），不判定为产品回退；完整 picker/AX 复验和首次设置态因中断未完成。Qwen3.8-Flash-Next/Qwen4-35B-A3B 权重未安装，两个例子是纯探针 fixture，不是 live checkpoint 验证。
- 红门:`ReasoningEffortHonestyTests` 覆盖两个用户例子、unknown/ignored、alias 过滤、默认歧义与 ledger 清理；现有 model-switch/session/UI/locale suites 锁定接线与持久化回归。

**12-28 fix(gui): 修复模型切换回退与上下文无障碍标签**
- 改进了:`ChatState` 统一 picker 选择入口，pending 切换时重选原模型可取消；会话列表刷新不再恢复转录，模型/会话绑定在版本校验后同步提交，避免旧异步刷新覆盖新会话。上下文用量改用独立无障碍名称，token 明细仍使用格式化 value。
- 证明:`make test-clt` → 3738 tests / 664 suites passed；定向回归 `ChatStateModelSwitchTests|ChatStateSessionTests|UIFocusDisciplineTests|LocaleTableCompletenessTests|LocaleResolutionTests` → 43 tests / 7 suites passed；较宽回归 `ChatState|Session|Transcript|EmptyTurn|Composer|FirstRun|ChatEmbedderGate|ModelSwitch|UIFocusDiscipline|Locale` → 334 tests / 68 suites passed；`make format-check` zero reformat；`make app` exit 0，delivery artifact check passed（coreai=no、minos=14.0）。
- 限制:部分隔离 GUI/AX 已验证（正常聊天、上下文 popover、受控 A→B→A）；立即连续重选的驱动器时序与首次设置态尚未闭环，不把构建或源码扫描当作视觉验证。
- 红门:`ChatStateModelSwitchTests.reselectingActiveModelCancelsPendingSwitch` 覆盖 A→B→A；`UIFocusDisciplineTests.contextMeterAccessibilityLabelIsPlain` 锁定纯无障碍 label。

**12-28 fix(gui): composer 合并为同一操作表面并修复会话切换**
- 改进了:`ChatView` 将模型、推理强度、上下文用量、附件与发送/停止控件收进同一个圆角 composer；模型与推理菜单显示当前值和勾选态，上下文以紧凑百分比入口打开精确 token popover，并为进度条与用量补 accessibility label/value；`ChatState` 在显式会话加载时递增 binding revision，并序列化模型切换任务，防止旧异步任务覆盖新会话。模型选择器文档同步更新。
- 证明:过滤回归 `ChatState|Session|Transcript|EmptyTurn|Composer|FirstRun|ChatEmbedderGate|ModelSwitch|UIFocusDiscipline` → 317 tests / 63 suites passed；定向回归 `ChatStateModelSwitchTests|ChatStateSessionTests|SessionResumeLedgerTests|UIFocusDisciplineTests|ComposerDraftPlacementTests` → 30 tests / 5 suites passed；`make test` → 3912 tests / 694 suites 中 3911 passed；`make format-check` zero reformat；`make app` exit 0，delivery artifact check passed（coreai=no、minos=14.0）。
- 限制:全量套件仅 `InspectUIClientLiveTests` 因宿主前台为 `loginwindow` 失败，与 composer 改动无关，不记作绿色证据；本轮尚未进行隔离 GUI/AX 视觉复测，不把构建或源码扫描当作视觉验证。
- 红门:`ChatStateModelSwitchTests` 覆盖重复选择、reload 使旧切换失效和新选择胜过旧激活；`UIFocusDisciplineTests.modelAndReasoningControlsAreOwnedByComposer` 会在控件退回工具栏时变红；`ChatStateSessionTests.sessionBindingAdvancesRevisionForSameModel` 锁定同一模型会话切换的 revision。

**12-28 feat(gui): 侧栏最近聊天与「新聊天」入口**
- 改进了:`SidebarView` 展示最近 8 个会话，点击后载入并切回聊天；聊天工具栏新增「新聊天」，清空当前草稿与撤销槽、保留历史会话，首次发送时创建新会话并刷新摘要。
- 证明:`make test FILTER='ChatStateSessionTests|SessionResumeLedgerTests|InterruptedPersistenceSQLiteTests|EmptyTurnTerminalStateTests|ComposerDraftPlacementTests|UIFocusDisciplineTests|LocaleResolutionTests'` → 61 tests / 12 suites passed;`make format-check` zero reformat;`make app` → BUILD_RC=0，delivery artifact check passed；AX 实测新聊天创建 session 3，旧 sessions 1/2 保留，recent 按钮可切回旧对话。
- 限制:本地 `make test-ci` 构建成功，但宿主机 xctest 在报告前 SIGSEGV，无测试总结；既有 host-only 问题，不把它算作通过。
- 红门:`ChatStateSessionTests.startNewChatClearsDraftAndLedger` 与 `UIFocusDisciplineTests.recentChatsAndNewChatAreWired` 会在草稿/ledger 清理或 UI 接线回退时变红。

**12-27 fix(config): 配置写入与恢复快照强制私有权限**
- 改进了:`ConfigRecovery` 以同一个安全写入 seam 创建 `0700` 配置目录、`0600` 配置与快照文件；有效配置即使在快照刷新失败时也会保留并告警，不再退回默认值；SettingsStore 的 YAML 写入沿用同一权限边界。
- 证明:`make test FILTER='ConfigRecovery|UnifiedApprovalPolicy'` → 19 tests / 3 suites passed；全量 `make test` → 3904 tests / 693 suites passed；`swift build -c release` 与 `make format-check` 通过。
- 红门:`ConfigRecoveryTests` 会锁定 good-path、`0600/0700` 权限与 round-trip 快照；`UnifiedApprovalPolicyTests` 会在 SettingsStore 写回丢失 YAML 权限边界时变红。

**12-26 fix(files): bound every file read before allocating**
- 改进了:`FileTools` 的读、内容搜索、二进制探测和编辑路径不再先 `Data(contentsOf:)` 读完整文件；regular file 最多读 `limit + 1` 字节，超限明确拒绝，`isBinary` 只读 1024 字节前缀。`edit_file` / `edit_lines` 以 `maxReadBytes` 为输入上界，写回校验也按 `maxWriteBytes + 1` 有界读取；`write_file` 用文件属性取得旧大小。
- 证明:修复前红样有 7 处 whole-file API，且 `edit_lines` 接受超限输入；新增 4 个 regular-file 用例覆盖精确上界、超限拒绝与不变写、前缀二进制判定和 unbounded API 扫描。全量 `make test-clt` → 3726 tests / 663 suites passed;`make format-check` 零重排;`make build` 通过。
- 红门:`FileToolsBoundsTests` 的 edit-input 和 no-unbounded-reads 用例会在回退到整文件读取或删除输入上界时变红；扫描同时 floor bounded-read 调用数，避免模式失配后空转通过。

**12-26 fix(mcp): bound stdio lines and fail closed on oversized output**
- 改进了:`MCPStdioTransport` 对管道 stdout 每行强制 8 MiB 上界（换行不计入内容）；超限清空缓冲并关闭传输，`MCPStdioClient` 将错误保留为 `.protocolError` 并携带 stderr evidence。行缓冲只扫描新读块，避免大半行触发二次方扫描。
- 证明:新增 5 个真实 stdio 用例覆盖恰好上限（带/不带换行）、多行与 EOF 残行、超限带/不带换行，以及 handshake 错误映射；全量 `make test-clt` → 3722 tests / 662 suites passed;`make format-check` 零重排。
- 红门:`MCPStdioTransportBoundsTests` 的 oversized cases 在移除上界或吞掉传输错误时会变红；边界用例同时锁定 delimiter 不计入内容和 EOF 半行语义。

**12-26 fix(parsing):agentic 流式截断的路由头不再泄漏成正文**
- 改进了:`ThinkTagParser` 在最终刷新时丢弃仍以 `<|start|>assistant` 开头且缺少 `<|message|>` 的不完整路由头；流式中继续 hold back，`<|start|> hi` 等普通文本保留。ATEM 测试 fixture 的 `<|message|>` 也与上游原文对齐（本地移植时少了 `>`）。
- 依据:上游 `coreai-models` #651 `0e52931`。修复前三种截断头（`assistant`、`to=user`、`to=self`）均在 `text(events)` 中出现，修复后不泄漏；既有 ATEM 与 tagPair 路径通过回归测试。只吸收 #651，不把后续窗口整体标为已裁决。
- 证明:`make test-clt FILTER='ThinkTagParser'` → 17 tests / 3 suites passed;全量 `make test-clt` → 3717 tests / 661 suites passed;`make format-check` 零重排。
- 红门:删除最终刷新 guard，新增参数化用例的三例会变红；ATEM 用例防止把路由头后的内容整块丢掉。

**12-25 fix(security):任意 hostname 不再绕过无密钥绑定门**
- 改进了:`LoopbackBinding` 只认 `127/8`、`::1` 与 `localhost`，删除把任意主机名 `local` 当作 loopback 的特殊情况；未解析或非 loopback 的 bind 在未配置 API key 时 fail-closed。
- 证明:新回归先红（`local` 同时通过分类与 gate），修复后 `make test-clt FILTER='LoopbackBindingTests|ServerAuthGateTests'` → 7 tests / 2 suites passed。
- 红门:`ServerAuthGateTests` 的 hostname 分类与无密钥拒绝断言会变红。

**12-25 fix(sqlite):执行与打开失败不再留下部分成功**
- 改进了:`SQLiteStore.exec` 迨完所有结果行并抛出后续步进错误；`open` 在 pragma 或 schema 迁移失败时释放连接、复位状态，重试不会误把失败连接当成已打开。
- 证明:两条新回归先红（`exec` 在首行后吞掉 `abs(INT64.min)` 错误，失败打开后仍可查询）；修复后 targeted 12/12，存储相关 `make test-clt FILTER='SQLite|AuditPersistence|PlanPersistence|ProjectStore|ReasoningPersistence|InterruptedPersistence|TruncationPersistence'` → 70 tests / 15 suites passed。
- 红门:`SQLiteStoreDMLTests` 的行返回错误与失败打开状态断言会变红。

**12-25 fix(security):审计轨迹在进入内存与 SQLite 前脱敏**
- 改进了:`AuditTrail` 在参数进入审计令牌、结果进入内存环、以及持久化写入和历史行读出时统一调用 `SecretRedactor`；新写入和读出面不再携带已识别的密钥，工具结果协议不变。
- 证明:新回归先红（SQLite `arguments_json`、`result_summary` 和内存环均含原密钥），修复后 `make test-clt FILTER='AuditPersistenceSQLiteTests'` → 8 tests / 2 suites passed；`make format-check` 零重排。
- 红门:审计边界绕过 `SecretRedactor` 或直接写入原始 `AuditEntry` 时，该测试变红。

**12-25 fix(sqlite):参数绑定与查询结果不再静默失真**
- 改进了:`SQLiteStore` 使用真正的 `SQLITE_TRANSIENT`、显式 UTF-8 字节长度和非空指针的空 BLOB;参数数量/绑定返回值及查询步进错误现在抛出,嵌入 NUL 的文本与空 BLOB 不再被截断或改写成 NULL。
- 证明:四条新回归在修复前均红(NUL 被截为 `before`、空 BLOB 变 `nil`、missing parameter 返回 NULL、`abs(INT64.min)` 后返回首行);修复后 targeted 10/10,相关存储套件 65/65,全量 `make test-clt` 3711 tests / 661 suites passed;`make format-check` 零重排。
- 红门:`SQLiteStoreDMLTests` 的四条精确断言;回退到 `-1` 文本长度、`String(cString:)`、忽略 bind/step 错误或把空 BLOB 读成 NULL 都会变红。

**12-25 fix(ios):Worktree 的 Process 辅助函数仅在 macOS 编译**
- 改进了:`SessionWorkspace.waitBounded` 与 `Process`/`ExecTools` 调用一起置于 `#if os(macOS)`;iOS 保留明确的 `gitFailed(unsupported on iOS)` fallback,不再因 Foundation.Process 不存在而无法编译。
- 证明:`xcodebuild build -workspace ocoreai.xcworkspace -scheme ocoreai -configuration Debug -destination 'generic/platform=iOS' -skipPackagePluginValidation -skipMacroValidation` → `BUILD SUCCEEDED`。
- 红门:CI `xcode-27 · iOS compile-only` 的 `Process` 未定义错误重新出现时,该编译腿会变红。

**12-25 docs(adoption):12-23 再次测量——stars 与 downloads 维持现状**
- 改进了:`docs/agent/adoption-ledger.tsv` 按每次运行追加一条采样;GitHub API 复核 stars=1、forks=0、watchers=0、open_issues=0、releases_visible=1、asset_downloads=3。同一日期有多行符合 ledger 的“一次运行一行”格式。
- 证明:API `/repos/uingei/ocoreai` 与 `/releases?per_page=100` 返回上述值;本次仅记录测量，不改变产品行为。
- 红门:下次 `scripts/audit-facts.sh` 的 ours-adoption 行会追加新采样,数值漂移需人工复核。

**12-25 feat(gui):聊天工具栏增加按模型的推理强度选择——与模型选择同一入口**
- 改进了:`ChatView` 用 `resolvedModelId` 解析当前模型或池默认模型,并将 `ReasoningEffortPicker` 放入现有 toolbar;Picker 按模型加载/保存 `ModelSamplingConfig.reasoningEffort`,默认项为 nil,选项与 Models 参数页一致。
- 证明:`make test-clt FILTER='PerModelSettings|SettingsStore|ReasoningEffort|ChatViewModelBehavioral|ApprovalTests'` → 135 tests / 27 suites passed;同一工作树的全量 `make test-clt` 3707 tests / 661 suites 和 `make release` delivery 检查通过。
- 红门:模型 ID 解析不一致、picker 未持久化或选项表漂移时,相关 settings/reasoning suites 会变红;GUI 视觉效果仍需 live AX 复核。

**12-25 chore(deps):mlx-swift-lm pin 推进到 e1862000d—— LoRA loss target-mask 修正随依赖到达**
- 改进了:`Package.swift` 与 `Package.resolved` 的 pin 一致升级到 `e1862000d`;上游该 commit 只修改 `Libraries/MLXLLM/LoraTrain.swift` 及其测试,ocoreai 在 `LLMLifecycleHandler.swift:228` 和 `:412` 直接传入 `LoRATrain.loss`;第三方许可证索引同步新 pin。
- 证明:`make test-clt` 全量 3707 tests / 661 suites passed,`make release` 的 delivery artifact check 绿;`DependencyPinStatementTests` 与 `ThirdPartyNoticesTests` 随相关 suites 通过。
- 红门:manifest、lockfile 与 license pin 不一致时,对应测试会变红。

**12-25 fix(parser):未闭合或不可读的 tool-call block 不再被静默丢弃——markers 与 body 作为文本保留**
- 改进了:`ToolCallParser` 在 closed block 无法解析为 call、以及普通格式 EOS 未闭合时发回 `.text`;newline 格式仍可在 EOS 解析完整 call,有效 call 前后的 unread block 不会吞掉有效 call。
- 证明:`ToolCallParserRecoveryTests` 新增 4 例精确断言文本与调用结果;`make test-clt` 全量 3707 tests / 661 suites passed,`make release` 的 delivery artifact check 绿。
- 红门:parser 回归测试会在 block 丢失、markers 改变或有效 call 被误吞时变红。

**12-25 fix(completions):/v1/completions 的 OOM 拒绝不再退化成「Engine unavailable」——`default:` 抹掉了另外三个面都会报的内存快照**
- 改进了:`catch let e as SchedulerError` 之后,/v1/chat/completions、/v1/responses、/v1/messages 与进程内直连各按三种拒绝分别作答,唯 /v1/completions 以 `default: throw AppError.engineUnavailable` 把其中两种压成一句泛化文案——同一压力在别的面上是 "memory 14 GB used of 16 GB budget",在它上面是什么原因都没有的 "Engine unavailable";拿不到原因的调用者无法决定是等、是换路、还是报 bug,GUI 也没有诚实的话可显示。改成与其余面一致的穷尽 switch:第四种拒绝种类出现时由编译器决定发生什么,而不是由 `default:` 吞掉。
- 依据:同族缺陷(拒绝原因在途中被压平)在 163edc3e 刚修过另一半;`SchedulerConsumedSurfaceTests` 已是钉住调度器被消费面的地方,parity 归它管,不新增 gate。
- 证明:该 suite 新增扫描例——Sources 内每个 `catch let e as SchedulerError` 的 switch 必须覆盖三种案例且无 `default:`(实测 6 处,下限 5,扫描自身失配即红);**红样本**——把本 handler 恢复成旧形状,该例当场红并指名 `missing ["oomRefused","admissionRefused"]` 与 `default: hides a future refusal case`,复原后 `make test FILTER='SchedulerConsumedSurface|Completions'` → 28 tests / 5 suites passed,exit 0。`make push-ready` 的 code-pattern audit、format-check(603.0.0 零重排)与 spell gate 绿。
- 红门:`SchedulerConsumedSurfaceTests`「every admission refusal names all three SchedulerError cases, with no default」(红样本本轮已采)。
- 账:本机 `make push-ready` 仍有两条红,都不是本轮造成的——① worktree-hygiene 报 3 条未提交路径(另一会话在 `ChatView.swift`、`ReasoningEffortPicker.swift`、`adoption-ledger.tsv` 上的在飞改动,本轮不碰也不 stash);② 提交集领先 origin/main,CI 尚未看过,push 之前它们按本仓规矩算未验证。

**12-25 fix(scheduler):队列满不再谎称「Engine pool exhausted (max: 0)」——拒绝机制与它撞上的上限一起送到五个面**
- 改进了:调度器在 `queue.count < maxQueueSize` 处拒绝(SchedulerActor.swift:180,默认 128),六个调用点把它统一映射成 `AppError.poolExhausted(0)`,文案是 "Engine pool exhausted (max: 0)"——机制错(引擎池从未拒绝过)且数字假(系统从未有过 0 这个容量),/v1/chat/completions、/v1/completions、/v1/responses、/v1/messages 与进程内 DirectInferenceClient 全部如此;没有任何调用点传过 0 以外的数,`(max: N)` 这个形状从未打印过一个实测值。修法是把上限从抛出点带出来:`SchedulerError.queueFull(capacity: maxQueueSize)` → `AppError.queueFull(capacity:)` → "Scheduler queue is full (max: 128) — retry shortly"。AppError 案例改名不是 wire 变更:body 的 `error.type` 由 HTTP status 推导(OpenAIModels.swift:2818-2825),status 保持 503(队列满是可重试的;OpenAIModels.swift:2538 记的是相反情形——12-09 openclaw 对一个永不改变的 503 重试 8 次)。DirectInferenceClient 的两处 `default:` 一并去掉:编译器判其死支("default will never be executed"),而死支会把未来新增的拒绝种类悄悄变成泛化文案。
- 依据:不变量 2(surface 不得声称多于引擎交付得起的)正落在一条 GUI 与外部 harness 都会读的错误行上;owner 12-24 指令("Bug fixes and reliability improvements")即本轮 buy-in。
- 证明:`SchedulerConcurrentTests` 新增 1 例,逐字断言两层的文案(scheduler 层 `Scheduler queue is full (max: 3)`、面映射层 `Scheduler queue is full (max: 3) — retry shortly`)与它携带的容量;`SchedulerLifecycleTests` 的 queueFull 断言改为带容量的精确相等:`make test FILTER='SchedulerConcurrent|SchedulerLifecycle|SchedulerConsumedSurface|AdmissionGate|EngineBusy|AnthropicErrorEnvelope'` → 57 tests / 12 suites passed,exit 0;`swift build -c release` 全树 Build complete。旧形状今日已不可编译——把上限放进案例本身就是点。
- 红门:`SchedulerConcurrentTests`「a full queue surfaces its own bound at both layers」——任一层文案或容量回归即红(sandbox 层,不碰 Metal)。
- 账:HTTP 缝上没有「先填满队列再读 body」的活体探针(要占满 128 个在飞请求),本轮把两层文案钉在缝下;真要补,按 `scripts/probes/` 的规矩走。

**12-24 fix(sqlite):worktree 的 git 等待有了期限——挂起的 git 操作不再永久 parks 会话任务**
- 改进了:`SessionWorkspace` 的私有 `git` helper 以无期限的 `proc.waitUntilExit()` 收尾——12-04 扫描点名的「CLI 设计路径之外最后一个无界进程等待」(open-items 注册在案:likelihood low、修复成本 trivial、「named here for the owner's buy-in, not fixed unasked」)。`createWorktreeSession` 经 `withCheckedThrowingContinuation` 骑在它上面:一次挂起的 `git worktree` 操作把会话任务永久 park,continuation 永不 resume。修法取该行点名的形状:新增 `waitBounded`(poll 到 `gitTimeoutSeconds`=30 s,到期经 `ExecTools.terminateProc` 升级——SIGTERM → 2 s grace → SIGKILL;该函数从 private 放开为 internal,kill 升级梯保持单一 home),超时 throw `gitFailed` 指名 step;读 rung 经 `gitOut` 的 `try?` 照旧落下一梯(resolver ladder 既有语义)。无新类型、无新 wire 字段、无新配置项。
- 依据:helper 的 doc 注释一直声称「`ExecTools.runSync` pattern」但只取了 temp-file 捕获那一半——本轮把 deadline 那一半补齐,声称与代码对齐。30 s 是命名判断而非调出来的数:本 repo 实测 `git worktree add` 0.16 s,期限只需区分「挂起」与「合法慢」(会话可绑定任意更大的 repo)。owner 12-24 指令("Bug fixes and reliability improvements")即该行等待的 buy-in。
- 证明:`SessionWorkspaceBoundedWaitTests` 2 例(快进程按期限退出且 status 完好;挂起的 `/bin/sleep 300` 在 0.3 s 期限被终止、`isRunning` 即假、全程 <10 s):`make test FILTER=SessionWorkspaceBoundedWait` 2/2;`make test FILTER=SessionWorkspace` 12/12(pointer、consumer precedence、真实 git 的 worktree happy/negative 路全绿——`git()` 的成功路由 happy-path 臂端到端驱动);**红样本**——摘掉 `waitBounded` 的 `terminateProc` 一行,挂起臂 0.328 s 内红于 `!proc.isRunning`(sleep 300 仍活)而快臂保持绿,复原后 2/2。`make format-check` 零重排。全量 `make test` **3877 tests / 690 suites passed**（0 红）。
- 红门:`SessionWorkspaceBoundedWaitTests`——`waitBounded` 被摘(编译红)或 terminate 行被摘(挂起臂红,红样本本轮已采)即红;`git()` 走 `waitBounded` 是接线事实,由编译与 happy-path 臂钉住。
- 账:① `App.swift` 的 `isPortInUse`(lsof 端口探测)同为 `launch()+waitUntilExit()` 无界等待,但无定罪失败在册、12-04 扫描未列它为缺陷、本轮未测 lsof 在本机的挂起行为——按「quote the failure before writing its guard」本轮不动;若哪天启动卡在该探测,形状照本轮(`waitBounded` 即取即用)。② 挂起臂的测试不带尾部 `waitUntilExit`(红样本下它会 park 300 s),`git()` 的尾部 wait 由 happy-path 臂背书;`#require` 在本树 Testing 版本需调用点显式 `try`(`EmbeddingsWireTests` 先例即 `try #require`),红样本的快红由断言序承担而非宏。

**12-23 fix(gui):围栏内散文不再显示原始 markdown——两个渲染分支共用同一条纯解码缝,判定可断言**
- 改进了:`ContentRouter` 的无围栏分支经 `AttributedString(markdown:)` 解码 inline markdown,但 `SegmentedContent` 的 `.text` 段仍走 plain `Text(segment.text)`——同一句散文在含围栏的消息里显示原始 `**粗体**`、在围栏外显示粗体(12-23 围栏配对轮「账」点名的剩下一半,open-items Batch 12-23b)。修法取该行关闭条件写明的最低梯级:解码抽为 `InlineMarkdownText.decodedInline`(纯函数,返 `AttributedString?`,decoded-vs-nil 判定可断言),新增 `InlineMarkdownText` 视图承载 font/lineSpacing/textSelection,两个分支都经它渲染;围栏散文由此也获得无围栏分支的 fallback 可选中。无新类型、无新 wire 字段。
- 依据:open-items(Batch 12-23b)预写的关闭条件是「可断言的纯解码缝或活树复验」——本轮取前者;共享视图是「同一散文在两个分支渲染一致」的单一 home,缺陷族(两个分支各自渲染)失去第二个发生地。
- 证明:`MarkdownProseDecodeTests` 2 例(围栏前后散文:解析器交还原始标记、缝消费为正确文本;无围栏走同一条缝):`make test FILTER=Markdown` 8/8;**红样本**——`decodedInline` 改为恒返 `nil`,两条 decode 例当场红(`decodedInline(...) → nil`),复原后 8/8。全量 `make test` **3875 tests / 689 suites passed**(0 红);`make format-check` 绿(测试文件一处原地重排接受后零重排)。
- 红门:`MarkdownProseDecodeTests`——解码缝被打断(恒 nil)即红(红样本本轮已采);任一分支回退 plain `Text` 属接线回归,本轮的缝逮不住那层(该行关闭条件自认此边界), 补救是活树复验。
- 账:① 接线层(两分支确实调用 `InlineMarkdownText`)无单元门——SwiftUI `Text` 非 Equatable,与该行记录的边界相同;活树复验(围栏散文格式与无围栏一致)欠下次 GUI 轮。② 测试断言标记消费与文本正确,不断言 per-run intent——run intent 在 Apple 解码器内部,不属本树契约;SDK 接口里 `AttributedString.Runs` 是不透明迭代器类型,逐 run 内省绕远。

**12-23 fix(gui):被取消的回合不再在重开会话后「复活」成完成态——`interrupted` 落库,用户停止的部分答案也进记录**
- 改进了:GUI 用 `ChatMessage.interrupted` 标记被取消的回合(徽章 + `cleanMessages` 据此把部分文本排除出模型上下文),但这个事实只活在内存:`messages` 表没有它的列,三条取消路各丢一半——① 引擎报取消(`stopReason == "cancelled"`,如 turn budget 主动拉闸):行落库、旗丢失,重开显示为完成回合;② 非 UI 取消:content 里只剩字面 `...[已中断]` 后缀,重开无徽章,且旗丢失后 `cleanMessages` 不再排除,标记文本回流进模型上下文;③ 用户按停止(`cancelInference`):部分答案只在内存,P0-3「保留部分响应」的承诺死于重开。修法照 `truncated` 列的现成梯级:新列 `interrupted INTEGER NOT NULL DEFAULT 0`(CREATE TABLE + probe-then-ADD 两腿)、`addMessage(interrupted:)`、三处 SELECT、行解码、`persistMessage` 参数、三条取消路各自带旗、`fromMessageModel` 两路重建旗;用户停止路的写入同步捕获会话句柄(停止不 await I/O,写入也不会改投随后打开的会话)。无新类型、无新 wire 字段;wire 道被取消回本就走 rollback 不落库,不受影响。
- 依据:12-13 的 `truncated` 列是同一缺陷族(回合终局事实只活在 live transcript)已走完的梯级,本轮是它的第二个消费者;harness 阅读(`docs/agent/harness-blueprint.md` § 5,mini-swe-agent 的 verdict-in-trajectory)点名的正是这个缺口——「the session record does not say how the turn ended」。`cleanMessages` 的活体排除行为已有门(`ChatViewModelBehavioralTests`),缺的一直是持久化往返这一半。
- 证明:`InterruptedPersistenceSQLiteTests` 4 例(往返 true/false 参数化、parts 路保旗且 reasoning 在前、窄 SELECT 解码 false、pre-migration 库 open 时 probe-then-ADD 得列且旧行读 false):`make test FILTER=InterruptedPersistence` 4/4;**红样本**——摘掉 `fromMessageModel` 平路的 `interrupted: mm.interrupted` 一行,true 例当场红、false 例仍绿(证 gate 逮的是缺陷不是形状);复原后 4/4。全量 `make test` **3873 tests / 688 suites passed**(0 红);`make format-check` 零重排。
- 红门:`InterruptedPersistenceSQLiteTests`——INSERT 列、SELECT 列、行解码、重建旗,任一条腿被摘,对应臂红(true 例是前三种摘法的红,重建腿单独有红样本)。
- 账:① ACP 道 `persistTurn` 的 cancel→持久化交互本轮未读:`session/cancel` 取消 turn task 之后被取消的回合是否带部分文本落库,没有测;新列默认 false 对该道是诚实默认,若测出同族缺口照本梯级修。② 徽章 + 字面后缀双标记(A/C 路 content 含 `...[已中断]`、徽章另渲染)是既有形状,活体与重开一致;收敛成单一标记是另一个 UX 决定,不在本轮。③ 活体验收(按停止→重开会话→徽章在)欠 owner 下次使用;单测已钉住持久化链每一腿。

**12-23 fix(gui):以代码围栏开头的消息整块代码退化为纯文本——空段在奇偶翻转前被跳过，围栏配对被打翻**
- 改进了:`MarkdownMessage.parseSegments` 按 ``` 切段、文本/代码交替,但 `if trimmed.isEmpty { continue }` 在翻转前跳过空段——以围栏开头的消息(coding agent 回答的最常见形状:模型直接 ```python 起手)第一个空段既不吃翻转也不吃代码,整块代码落进文本分支:无代码底色、无语言标签、无复制按钮,语言名渲染成正文第一行;同机制还让空围栏对(```\n```)把其后正文吞成代码块。修法一条规则:奇偶是位置的——每段恰好消费一次翻转,空段只跳过追加、不跳过翻转。无新类型、无新 wire 字段;转录气泡、流式预览、会话重建三个渲染调用点同文件自动跟上。
- 依据:无围栏分支自己的注释记着同族定罪——plain `Text` 曾因 "displayed raw markdown syntax instead of formatting" 被修成 `AttributedString` 解码,围栏分支是那次修复漏掉的一半;本轮收掉同一渲染器里该缺陷族的这一例。
- 证明:`MarkdownSegmentTests` 6 例(fence-first 成代码且语言/正文逐字、围栏前后文本不变、流式未闭合围栏、双块顺序、空围栏对不加段):`make test FILTER=MarkdownSegment` 6/6;**红样本**——复原旧形状(空段跳过置于翻转前)当场 4 例红,含空围栏对例(旧形把 "after" 吞成代码),证 gate 逮的是缺陷不是代码形状;复原后 6/6。全量 `make test` **3869 tests / 687 suites passed**(0 红);`make format-check` 零重排。
- 红门:`MarkdownSegmentTests`——空段跳过回到翻转前即红(红样本本轮已采)。
- 账:围栏间散文段仍走 plain `Text`,而无围栏分支已解码 inline markdown——同一句散文在含围栏的消息里显示原始 `**粗体**`。本轮不改:解码决定没有可断言的单元面(SwiftUI `Text` 非 Equatable),冻结期不交付无门渲染改动;已记 open-items(Batch 12-23b),关闭条件是可断言的纯解码缝或活树复验。

**12-23 eval(scaffold):预注册 A/B 完成——B 不输 A，删除保留**
- 改进了:同 HEAD `ec0cdf08` 的两个隔离 worktree 构建的 release 对照,arm A 恢复 scaffold,arm B 保留删除;默认 45 task、k=3、交错 A,B,A,B,A,B 在 `LiquidAI/LFM3-1.7B-MLX-4bit` 上跑完。预注册文件及冻结判定规则未改。
- 证明:A `42/42/41`、B `42/42/41`;135 个配对细胞中 b=1、c=1,精确 McNemar **p=1.0**,六轮均无 faults,所有条件仅 `binary` 不同。B 不低于 A,按冻结规则判 **DELETE**,当前 scaffold 删除保留;此 verdict 只限该 checkpoint 与 task set,不外推其他模型。原始结果:`/tmp/ocoreai-scaffold-results-1223`。
- 红门:现有 `_conditions.py` 的 `binary_token()` 与 `_repeat_stats.py` 的 binary hypothesis 接受该配对,未新增 gate。原 12-23 “裁决暂扣”的欠账由本条关闭,open-items 同步记录。

**12-23 fix(engine):一次持久化回合不再并发加载嵌入模型——合流锁落在 actor 的 await 缝上**
- 改进了:`EmbeddingService` 是 actor,`ensureContainer()` 的守卫是 `if let container { return container }`;actor 在每个 `await` 处释放隔离,所以这道守卫**不是锁**——凡在首次 `self.container = container` 落地前进入的调用者,各自走完整条候选梯。调用侧把它放大:`persistConversation` 给本回合新增的每条消息各起一个 `Task`,而首回合的 `additions` 是整段客户端历史。活体实测(本会话,debug 二进制 + headless `serve` + 一次 8 消息历史的非流式 `/v1/chat/completions`):`Embedding weights resolved` 与 `Embedding model loaded` 各 **5** 行,即五个 350M 容器同时驻留、四个被静默丢弃。修法取树内既有形状而非新抽象:`HearingProbeState.once` 早已用 `inFlight: Task<…>` 让并发调用者加入同一次探测(`Multimodal/HearingReadiness.swift`),`ensureContainer` 现在同形——命中缓存直接返回,否则加入在途 attempt,`defer` 清空以便失败后熔断器仍能自愈探测。没有新类型、没有新 wire 字段、没有新配置项;候选梯与熔断词逐字未动,只是搬进了 `loadCandidates()` 这个有名字的家。
- 依据(取其精华,去其糟粕):上游 `EmbedderModelContainer` 用 `SerialAccessContainer` 保证 `perform` 单线程(`~/references/mlx-swift-lm/Libraries/MLXEmbedders/EmbedderModelContainer.swift:29-68`,HEAD `0566fdf` 读),即**推理**本就串行,重复的是**加载**——所以修加载、不给推理加锁。**没取它的形状**:上游容器归调用方所有,没有"进程内一个"的服务级语义;本树要的是后者,合流点因此落在本树这一层,而不是上游。
- 证明:同会话闭环,四层。① **活体前后对照**:同一请求、同一路径的二进制,修前 `loaded` 5 行 → 修后 **1** 行。② 新门 `EmbeddingLoadCoalescingTests`(20 个调用者竞一次在途加载):`make test FILTER='Embedding|Embedder'` **37 tests / 8 suites passed**。③ **红样本**:临时摘掉 `if let running = inFlight` 一行,同门转红且数值说话——20 个调用者各起一次 attempt(`answers` 全为 `"attempt 20"`、`attempts started: 20`),所以它红的是这条缺陷,不是代码形状。④ 全量 `make test` **3861 tests / 685 suites,红 1**;该红是 `TelemetryTruthfulnessTests` 的源码扫描,红在**另一 session 未提交**的 `ChatHandler.swift` 删除上(HEAD 有 1 处 `toolCallCount: acc.toolCalls.count`,工作树 0 处,删除行在其 diff 第 28 行),与本改动无关。`make format-check` 零重排。
- 红门:本轮不新增门(冻结期)。合流契约落在既有文件 `EmbeddingCircuitBreakerTests.swift` 里新增的一个 suite——它是本缺陷要求的回归测试,不是一道新的常规闸。它**无权重可跑**:用 `loadAttemptOverride` 替换整次加载,因为 `EmbedderModelContainer` 没有真实张量就构造不出来;那个 override 只替换"一次加载尝试",熔断谓词、候选梯与两句拒词仍是真代码。
- 账:两件,都记 open-items。① **扇出未修**:`persistConversation` 仍每条消息一个 `Task`,且 `SemanticSearch.embedMessage` 内部再各起一个 `Task`,外层 `Task` 因此纯冗余。合流后代价从"N 次加载"降为"N 次串行前向",而 `EmbeddingService.embedTexts` 这条**批量缝本就在**、wire 侧 `/v1/embeddings` 已在用;改它要动 `ChatHandler.swift`,而该文件正被另一 session 改(两个 hunk 删 ThinkingTelemetry),提交该路径会把他们的半成品一起提交,故本轮搁置并留证据。② 活体那个 **5** 是**非确定**的:真实加载慢于调用侧循环,只有先到达者挤进首次赋值之前,所以生产上是 1..N 而非固定 5——这恰好说明为什么门要竞 20 个而不是 2 个。

**12-23 refactor(prompt):关键词选出的推理协议脚手架删除——成本早已实测,收益从未被测,消融裁决暂扣**
- 改进了:`MessageBuilder` Phase 7 曾按 `ComplexityAnalyzer`(关键词分类)给**每一个**回合的 system 消息追加一段任务形状脚手架(`## Reasoning Protocol` / `## Code Protocol` / `## Calculation Protocol` …),再由 `ThinkingBudget` 乘一个倍数,而那个倍数唯一的输入是 `ThinkingTelemetry` 的启发式质量分——由本回合自己的 finish reason 与输出长度算出,又喂回band。预注册文件自己的话:**"A closed loop with no outside signal."** 本轮删除整条 lane:`Reasoning/{ComplexityAnalyzer,ThinkingBudget,ThinkingTelemetry}.swift`、`Agents/AgentLoop.swift` 与 5 个测试文件,`MessageBuilder` 的 Phase 7,以及 `ARCHITECTURE.md` / 两份 README / `instruction-channel.md` 里对应的声称。**上游的 reasoning 约束一条未动**(`GenerationComponents.applyingThinkingBudget` → `ThinkingBudgetProcessor`,预注册明写 untouched),`ThinkingBudgetPolicy` 那个 thinking/answer 拆分也原样存活。
- 依据:**成本侧早就测过,收益侧从来没人测过。** 代价是线面自己的计数器给的:`.code` +82、`.math` +59、`.json` +42 prompt token(open-items 的 `completion_tokens` 行),而同一行还记着分类器当时**为普通英语买下这些协议**——"api" ⊂ capital/rapid 给一道地理题买了 +82 的代码协议,"object" ⊂ 散文买了 +42 的 json 协议。收益侧:`git log -S scaffold -- CHANGELOG.md` 为空,而仅有的两个测试(`ReasoningScaffoldTests`、`ComplexityAnalyzerTests`)断言的是**注入发生了**,从不是**注入有用**。所以删除的方向不需要消融来批准:一段没人证明过收益、且每个消费者都在付费(包括从未要求过的)的 prompt 内容,举证责任在"留"的一侧。
- 证明:`swift build` 绿;`make test` 全量 **3861 tests / 685 suites passed**(0 红);`make audit` 全绿;`make format-check` 零重排。完整性核过:已删符号在 `Sources/` `Tests/` 零悬空引用,残留全是注释或对"不存在"的断言(`TelemetryTruthfulnessTests` 扫 `AgentLoop.run(` 断言无生产者);测试侧由作者改成断言新状态(`MessageBuilderTests:81` 记录脚手架已删)。
- 红门:本轮不新增门(冻结期)。**删掉的门要说清删的是哪一半**:`TelemetryTruthfulnessTests` 有两条 `toolCallCount` 扫描断言的是那条校准信号,信号随 lane 删除后,`toolCallCount: acc.toolCalls.count` 在 `DirectInferenceClient.swift` 已 **0 次出现**——一条判红,隔壁 `toolCallCount: 0 == 0` 则**恒真空转**(针已不存在,正是 AGENTS.md 点名的失效形态)。该文件**不在作者改过的清单里**,是这次重构唯一漏掉的一块;本轮据此重写它:去掉两条随信号失效的断言,保留 `acc.consume(event.kind)` ≥2 与 `case .toolCall(let tc):` ≥2 ——`TurnAccumulator` 是唯一 reducer、喂给线面,那两条仍在守真东西。
- 账:**消融未跑,裁决暂扣,且这是本轮唯一的欠账。** `scripts/eval/scaffold-ablation/PREREGISTRATION.md` 在跑任何一臂之前冻结了判定规则,其第三条明写"跑不了的臂不是裁决:**删除不落**";而该目录下**只有这一份文件**——对照先例 `text-ablation/` 有 `arms/`、`run_arms.sh`、`ROUND-*.md`、评分与泄漏审计。所以本轮**不声称**"实测无影响",只声称"移除了未被挣得的复杂度,定价它的那一跑仍欠着"。这是对那条冻结规则的**明写偏离**,理由与残险记 open-items(关闭条件与实测代价都在那里)。折入的 `adoption-ledger.tsv` 5 行是日常仪器的输出,非本改动所生,按"记账随它记录的提交走"一并落,不另起记账提交。

**12-23 fix(sqlite):回合的语义索引改为一次批量调用——不再每条消息一个 Task,批量缝本就在**
- 改进了:`persistConversation` 过去给本回合新增的**每条**消息各起一个 `Task`,而 `SemanticSearch.embedMessage` 内部又各起一个 `Task`——外层那个纯冗余,因为 `embedMessage` 只是 `async` 以便被 handler 调用,自身立即返回。首回合的 `additions` 是整段客户端历史,所以冷路径按消息数付费。现在回合的行在循环里**收集**,最后**一次** `indexMessages` 批量嵌入并逐行写库:一个 `Task`、一次 `EmbeddingService.embedTexts`、一处整批告警(失败报一次条数,单行写失败仍各自报)。`embedMessage` / `embedMessage_impl` 随之外撤——没有第二个调用者,留着就是第二份契约。
- 依据:**这是消费既有缝,不是新机制。** `EmbeddingService.embedTextsDetailed` 一直在,线的 `/v1/embeddings` 经 `SemanticSearch.embedTextsDetailed` 走它;`embedTexts` 是它只取向量的薄包装。所以本轮是那条缝的**第二个消费者**(footprint ladder 的「扩展现有缝」层),没有新类型、新 wire 字段或新配置。批量长度**不另加闸**:线的 `embeddingsHandler` 同样不封顶 `input.texts`,在这里加一个上限会是没人要求的守卫,而失效尚未被测到。
- 证明:同会话闭环。① **活体**(`OCOREAI_DATA_DIR` 指向临时库,不碰真会话库):一次 8 消息历史 + `session_id` 的非流式回合 → `Embedding weights resolved` **1** 行、`Embedding model loaded` **1** 行、`semantic embed` 告警 **0** 行,且库里 **5 行消息 / 5 行带向量**。② **数字互证**:那个 5 正是当初 5 次并发加载的来源——`additions` 是 5(4 条 user + 1 条回复),旧代码即 5 个 Task → 5 次 `ensureContainer`;机制与计数对得上,不是凑巧。③ 新门 `PostTurnIndexBatchingTests`(2 条):`make test FILTER='Embedding|Embedder|PostTurn'` **39 tests / 9 suites passed**。④ 全量 `make test` **3863 tests / 686 suites passed**(0 红);`make format-check` 零重排。
- 红门:本轮不新增门(冻结期),这条是缺陷要求的回归测试。它**先钉前提再钉形状**:`func persistConversation(` 在位(否则搬家的 hop 会让零命中看起来像通过)、`embedMessage(` 不复现、`indexMessages(` 恰 1 处、`pending.append(` 恰 2 处(行循环内一次 + 助手行一次)。**红样本**:删掉助手行那次 append → 恰好 `== 2` 那条判红并带出自己的消息。**门的边界写在文档里**:这些是接线扫描,能抓「每行嵌入回来了」与「收集塌成一次」,**不**证明批量产出正确向量——那一半是上面①的活体行,两者互为指针。
- 账:上午那条「扇出未修」随本条关闭,其关闭条件(一回合一次 `Embedding model loaded` **且** handler 一次索引调用)两半都在①里量到。仍未做、且明写的一件:批量的**上界**没有闸,因为线的同一缝也没有;若将来出现一条大历史把单批撑爆的实测,再按那次失效加,而不是现在预防。

**12-22 fix(engine):MTP 工具循环被轮次上限截断时,终局如实报 cap——不再借用上一 pass 的自然停止原因**
- 改进了:MTP lane 的工具循环有 10 轮硬上限(`maxMtpToolLoop`),但循环因**耗尽轮次**退出时,终局 `.done` 过去复用最后一个生成 pass 的停止原因(通常是 `.eos`):第 10 轮的工具调用已被派发、结果已写入历史,模型从未读到它,而 OpenAI 面据此报 `finish_reason: stop`、Anthropic 面报 `stop_reason: end_turn`,GUI 也不挂截断标记——一个被 harness 掐断的回合对外声称了自己没挣到的完成,正是 Invariant 2 的反面,也是同回合 TurnBudget 落账时点名没取走的那一半。本轮把它收进已有的家:lane 顶部的纯函数 `mtpLoopTerminalStopReason`(与 `mtpToolBoundaryHistory`/`mtpHistoryOrphan` 同级)裁定终局词——封顶→`.maxTokens`(OpenAI `length`、Anthropic `max_tokens`、GUI `truncatedByBudget` 三条既有降级路自动跟上),未封顶→逐字保留 last pass 的理由;lane 在循环体尾记 `mtpEndedOnRoundCap`,自然退出的 guard 与 stall 的 `break mtpToolLoop` 都不经过该行,故 cap 只会在真正耗尽轮次时置位;封顶另留 warning 日志(下一次 live 运行的日志行就是这个出口的仪器)。没有新枚举值、没有新 wire 字段:取的是这两个面本来表示「被限截断」的那一个词。
- 依据(取其精华,去其糟粕):codex 把回合中止原因建模为封闭枚举并挂在回合终局事件上——`TurnAbortReason{Interrupted, Replaced, ReviewEnded, BudgetLimited}`(`~/references/codex/codex-rs/protocol/src/protocol.rs:4866-4871`,HEAD `8815ff08e4` 读),被 cap 的回合说 cap 的词,绝不复用自然停止;`mini-swe-agent` 的带名 `exit_status` 同理。**没取它的形状**:codex 有自家协议,可为 turn 单开终局事件;我们的 OpenAI/Anthropic 面只有 `finish_reason`/`stop_reason` 这一个既有词位,新造 wire 词会破坏客户端——规则照取,落点在既有枚举的 cap 词上(footprint ladder 的「扩展现有缝」层)。
- 证明:同会话闭环。`swift build` 绿(16.3 s);`make test FILTER='MTP|TurnBudget'` **45 tests / 8 suites passed**(含新套件与相邻的 TurnBudget 扫描,零相互干扰);`make format-check` 对新增/修改文件零重排。新套件 `MTPToolLoopCapTerminalTests`(3 条):cap 优先于每种 last-pass 理由(5 臂参数化)、未封顶逐字保留 + nil 兜底(4 臂)、加一条精确计数扫描——seam 定义+调用恰 2 处、`lastStopReason ?? .maxTokens` 形状在文件里恰 1 处(只许活在 seam 体内)、flag 声明/置位/日志/终局恰 4 处。扫描的必要性本轮亲测:第一版断言写成「文件里不许出现该形状」,被 seam 自身的兜底文本判红,收紧后才对——它同时封住了「别的 lane 再抄一份兜底」的回归路。共享工作区全量 `make test` **3860 tests / 684 suites,红 2**:①`TelemetryTruthfulnessTests` 的源码扫描红在**另一 session 未提交**的 `DirectInferenceClient.swift` 删除上(diff 里 `-toolCallCount: acc.toolCalls.count`),②`PerRequestMetrics` 计时套件单跑绿(并发时序 flake);两条都与 `.done`/stop-reason 无关,本轮域内全绿。基线 3960/696 → 3860/684 的减少同样来自那条未完成的脚手架清除,不是本轮。
- 红门:本轮不新增门(冻结期),回归由新套件承载(缺陷要求的回归测试是修复的一部分)。今天不能变红的那一层写明白:**真实 MTP drafter 上一次完整 10 轮封顶回合的端到端没有被跑过**——它要 `Qwen3.6-35B-A3B-MTP-4bit` 权重与整轮 GPU。关闭条件与仪器:live 日志出现 `MTP tool loop hit its round cap` 的那次运行里,wire 同帧报 `finish_reason: length` 即闭环(日志行即锚点);同族未修一并入账——std/reasoning lane 的 `lastStopReason ?? .eos` 兜底在 pass 没报理由时仍答 eos,等 delta #2 的消费者一起收。
- 账:`docs/agent/harness-blueprint.md` delta #1 划掉「MTP 封顶借用停止原因」并写明同族残差(std lane `?? .eos`);codex 的 `TurnAbortReason` 作为 delta #2(把回合结果命名为值)的标准形记入同一文件,本轮不实施。

**12-22 feat(harness):回合第一次有上界——`TurnBudget` 在注册表咽喉计数、过半告警、越界拒绝，被拒后再调即结束回合**
- 改进了:回合级预算在产品里此前**不存在**。`step_limit`/`cost_limit`/`wall_time_limit` 只活在 `scripts/eval/` 的评测纪律里;std lane 直接坐在上游 `ChatSession` 的 `restart:` 循环上(模型继续调工具就继续生成,本树不持有任何循环),loop net 只拦「同一个调用不再产生新信息」,于是每轮换花样但始终不收敛的小模型可以无限转圈,唯一出口是人按停止键。这一轮把界装上,且只有一个家:新 `Agents/TurnBudget.swift` 持阈值、两条模型可见文案与「第二次拒绝结束回合」这条规则;计数落在 `ToolRegistry.call`——两条引擎 lane、GUI 直调与外部 MCP `tools/call` 都过这个咽喉,所以没有 lane 能漏装,被拒的尝试也照计(不付代价的拒绝是可续签的拒绝);到 32 把 `<turn-budget>used/cap</turn-budget>` 附在工具结果尾部(走 steering 与 perception 已在用的通道,不开第二个注入口),到 64 在 preflight 之前拒绝(`ToolError.turnBudgetExhausted`;请人批准一个回合已经付不起的调用,是 `checkExecBreaker` 已经拒过的 wart),被拒后仍再调一次即 `EnginePool.enforceTurnBudget` 由 lane 自己拉 cancellation,回合结束。
- 依据(取其精华,去其糟粕):`~/references/goose` 的 `MaxTurnsOperation`——预算过半就把 `<turn-budget>` 注入模型自己可见的上下文、结束时给成句理由而不是沉默;`mini-swe-agent` 的类型化 limit 退出。**没取它的数字**:goose 出厂 `GOOSE_MAX_TURNS=1000`,因为云端 agent 等得起自己的失控,而本机一轮是几秒 GPU。数取自本树自己的会话库(`~/Library/Application Support/ocoreai/data/ocoreai.sqlite`,198 MB):21 850 回合中人驱动的最重一回合 8 次派发,最重的自动化会话(openclaw 测试流)36 次,故上界 64、告警 32——这是失控网,不是工作预算。同时记下反例,免得下轮又去加编排层:`mini-swe-agent` bash-only 仍 >74%,与本树 40 工具面输 7 个任务的实测同向。
- 证明:同会话闭环。`swift build` 绿;`make test FILTER='TurnBudget|Tool|Loop|Exec|Std|Approval'` **808 tests / 172 suites passed**;全量 `make test` **3960 tests / 696 suites passed**(基线 3952,净增 8 = 新套件 8 条,零回归)。新增定向套件 `TurnBudgetTests`(8 条,全部精确值):预算阶梯每个边界(0/1/31/32/63/64/65/10000)、两条模型可见文案逐字、`toolRecoveryText` 仍守 `[tool_error:` 前缀且吞掉 stall 分支即红、真实 `ToolRegistry.call` 上第 64 次通过且带告警尾、第 65 次 `refused:65/64`、第 66 次仍拒(计数不因拒绝复位)、同会话两回合各 64 不拒、无 turnToken 不受界,以及一条自带地板的源码扫描(两条 lane 各调一次 `enforceTurnBudget`、计数与决策在注册表各一处)。
- 红门:本轮不新增门(冻结期);新行为由上面那条定向套件承载(root:缺陷要求的回归测试是修复的一部分,不是新门)。今天不能变红的那一层写明白:**真实模型上一整条失控回合的端到端没有被跑过**——它要加载模型并烧完整轮预算。关闭条件与仪器都在:下一次 k=1 记分板行里注册表那行 `Turn tool budget exhausted for '…'` 不出现(日志即证据;出现即说明网收进了正当工作,改的是数不是测试)。已记 open-items,连同 FM lane 的残差(macOS 27 路上第二次拒绝只是文案、不是停止)。
- 账:`docs/agent/harness-blueprint.md` § 2 与 § delta 同步——delta #2「Bound the turn」标记落地并写明没取走的部分(cost 界、wall-clock 界、MTP 自身 10 轮上限仍以 `lastStopReason ?? .maxTokens` 收口而谎报停止原因),delta #1「把回合结果命名为值」因这次落地而变锐:回合结果现在在咽喉处可知,而 `TurnAccumulator` 已经把每个引擎事件折成一份回合记录,所以那是既有类型上的一个字段,不是新面。

**12-22 ci(package):打包彩排搬回正戏的座位——`macos-26` 的 26.6 编译器拒绝每个 Qwen4-capable lm pin;这条红也终于报得出因**
- 改进了:①`package.yml` 的 dry-run leg 从 `macos-26` 改到 `xcode-27`。它是 `ci.yml` 的 `release`(Release DMG)的彩排,而 `release` 坐在 `xcode-27`(`f17adc02` 把 build/release legs 整体搬过去时,这条是**唯一漏下的 macOS leg**);彩排与正戏用不同编译器,证书就是空的。②producer 失败路径去掉 `ci-annotate.sh --pattern '.'`:`.` 匹配每一行,「按原因选行」退化成「取末 N 行」,于是这条红连跑三次,读者能看见的只有 `BUILD FAILED / (3 failures)`,而编译器那句 `error:` 一直在同一个 log 里、在它上面。缓存键 `spm-deps-macos-26-*` 故意留原样:`ci.yml` 搬过座位的两条 leg(`build-appstore`、`build-ios`)同样保留该命名空间,换座位不该付一次冷 resolve。
- 证明:头与结论逐一对上——dry-run 在 `191bdfa76`(Qwen4 窗口之前的回撤 pin)两个 head 绿(run 50643580063、50599316152),在 Qwen4-capable pin 三个 head 全红(`4ad907635`:50670705299、50879893336;`0566fdf77`:50912516577),失败主体逐字相同:`CompileSwift normal arm64 (in target 'MLXLMCommon' from project 'mlx-swift-lm')`,3 failures。所以**不是**这次 pin bump:bump 之前的 head 同红。本机同 pin、Xcode 27.2 直接跑 `bash scripts/ci-materialize-metallib.sh` → exit 0,`rung: swiftpm-product · 5491712 bytes`;annotate 改动用同形 log 同会话对照:旧参数不发布 `error:` 行,新参数发布的正是那一行。YAML 经 psych 解析(`runs-on: "xcode-27"`,9 steps 完好),`audit-gate-citations.sh` 与 `ci-annotate.sh --selftest`(9/9)绿。
- 红门:本轮不新增门(冻结期),用的是已存在且已在红的那条:`package.yml` 自己的 `scripts/ci-status.sh` 计数——这条 leg 红即停 tag。**终判同轮就到**:推送本身触发了该 lane,run 50950511032 在 `xcode-27` 上 `success`——整条彩排(producer → DMG → GUI 窗口证明 → probe 41)第一次在 Qwen4-capable pin 上全绿,producer 落点 `rung: xcode-derived-data`;镜像差异同时被量出:`swift=6.3.3`(macos-26)编译 `MLXLMCommon` 死、`swift=6.4.4`(xcode-27)通过。`toolchain-contract` 的 R1 也一并量过:新座位上打印 `sdk=26.5 coreai=no`,合同照绿,所以 `OCOREAI_TARGET_SDK=macos27` opt-in **确认不需要**——当初不预先加它是对的(彩排必须与正戏同形,替没量过的条件预先消音是新守卫、不是修复)。
- 账:region-checker 那条上游等待(`docs/agent/region-checker-upstream-report.md`,等 owner 粘贴)多了一个下游座位作证据;上游报告要的 `error:` 原文在 CI 里一直被吞,下一次红才拿得到——本轮上游 `0` 条回音(mlx-swift-lm `is:issue region checker` 与 org 内 `in:title checker` 均 0)。

**12-22 ci(release):发布正文的增量段在 depth-1 克隆里恒等于「First tagged release」——release job 的 checkout 改取全历史**
- 改进了:`ci.yml` 的 `release` job 的 `actions/checkout@v4` 补 `fetch-depth: 0`。该 job 用 `scripts/release-notes.sh` 渲染发布正文,而它的基线是**本地第二新的 tag**(`git tag --sort=-v:refname | sed -n 2p`),渲染动作是 `git diff <该 tag>..HEAD`;`actions/checkout@v4` 默认 `fetch-depth: 1`,浅克隆里既没有第二个 tag、也解不开那条 diff,脚本于是走它自己的首发行分支,而那句 `First tagged release — the full engineering diary is CHANGELOG.md.` 就是 `DELTA`,`DELTA` 又内插进 `gh release create --notes "${NOTE}"`。也就是说:自打标起每一个版本对外发布的正文,都会写着「这是第一个发布」。
- 证明:物理复现,不引文档。`git clone --depth 1 --single-branch --branch v0.1.21` 出来的克隆里 `git tag --sort=-v:refname` 只有 1 条 → `sed -n 2p` 为空(实测打印 `[]`)→ 走首发行分支;同一表达式在本机全历史克隆里给出 `v0.1.20` 并渲染出真实标题(本轮开头那次 render 就是它)。唯一未在 Actions 内部实测的一环是「checkout 默认 depth=1」这一工具默认值,探针克隆是它的同形替身——按推断标注。**过夺一并杀掉**:`scripts/version.sh:14` 的 `git describe --tags --abbrev=0` 在同一个浅克隆里照样返回 `v0.1.21`(实测),所以 `VER` 与资产命名从未受累,这不是「版本也坏了」。
- 红门:本轮不新增门。该 leg 的关闭门是它自己的首次执行:`gh run list --event release` 至今 `[]`,即 `release` 从未跑过,这条缺陷因此也没人见过;`fetch-depth: 0` 之后两端都在本机量过(浅克隆空基线 / 全克隆正常 render)。
- 账:今天 origin 只剩**一个** tag(`gh api /tags` 仅 `v0.1.21`——`v0.1.20` 的 tag 已被删除),而本机 tag 集合仍留着它,这正是本机 render 报「since v0.1.20」、而干净克隆无处可解的原因;`v0.1.20` 的 Release 与其资产一并消失(活动下载数随之从 14 归 2,故 `adoption-ledger` 的 `asset_downloads` 列**不是单调增**的,任何把它当增长信号的读法都会读到假退步)。删除是 owner 的动作,本轮只记录事实与后果。

**12-22 fix(tools):exec 的沉默与路径拒绝各自带上下一步——空输出不再消失,读不到的路径报出邻居**
- 改进了:两处 harness 契约,都收在已有的家里,不新增模块(footprint ladder 最高一层)。①`ExecTools.format` 过去在 stdout/stderr 双空时只吐 `end of process output` + `exit code: N`,沉默被丢掉——而沉默本身是关于这条命令的事实,小检查点会把「判定之上什么都没有」读成失败,或者干脆编一段输出。新增 `ExecTools.noOutputLine`,双空时首行如实说明无输出;仅 stderr 有字时**不**声明沉默(那是一句假话)。同一轮删掉 `ExecSessions` 自己那套 `truncate`/`maxReportChars`/report 拼装,改为路由进 `ExecTools.format`:一个决定一个家,截断、退出码行与沉默声明从此不可能在两个 exec 面上漂移(此前两份代码各自注着「mirrors ExecTools」,即两份都可能是错的那份)。②`FileTools.pathContext` 过去只回答「去哪看了、谁锚定的」;新增 `FileTools.directoryNeighbours`,在拒绝里追加该目录实有的条目(排序、目录带 `/`、超过 24 条时写明总数与剩余数),父目录不是目录或不可列时返回 nil——宁缺毋假。`read_file`/`edit_file`/`edit_lines` 三条拒绝同时受益。
- 依据(取其精华):①SWE-agent 的 ACI finding 4——`~/references/SWE-agent/docs/background/aci.md`:「When commands have an empty output we return a message saying "Your command ran successfully and did not produce any output."」②邻居列表是 `WorkspacePathAnchorTests` 自己记下的那次 4/9 board 缺陷的**另一半**:那次修了锚点(相对路径落到哪、拒绝里报出绝对路径),没修「目录里有什么」,而后者才是把「读不到」变成「换个名字再试」而不是「报告失败」的那一半。反面一并记下:`mini-swe-agent` bash-only 仍 >74% (`~/references/mini-swe-agent/README.md`),与本树 40 工具面输 7 个任务的实测同向——每声明一个工具都是模型每轮都要付的税。
- 证明:同会话闭环。`swift build` 绿;`make test FILTER='Exec|WorkspacePathAnchor'` **76 tests / 16 suites passed**;`make test` 全量 **3952 tests / 696 suites passed**(基线 3950,净增 2:空输出/仅 stderr 两臂、会话路活体沉默契约、邻居列表排序+上界+文件父目录为 nil,减去随符号消失的 `ExecSessionManager.truncate` 边界测试)。`make format-check` 零文件被重排。
- 红门:本轮不新增门(冻结期)。契约由既有套件承载——`ExecCommandToolTests` 的精确等值断言(双空 / 仅 stderr 两臂,`out ==` 而非 `contains`)、`ExecSessionsSpawnTests.spawnSilent` 的活体 `true` spawn、`WorkspacePathAnchorTests.refusalNamesTheNeighbours` 的排序+上界+nil 三臂。
- 账:三轴裁决落地 `docs/agent/harness-blueprint.md`(coding agent / harness / RSI:harness2 的八组件盘点与本树六件在位、`autoab.sh` 与 `autoresearch` 的同构、采纳两条 / 拒绝四条、余下四条 delta 按「今天有没有消费者」排序),`docs/agent/docs-map.md` 登记一行。八组件里 subagents 是**拒绝**(owner mandate,记在 `ExecTools.swift` 头部),scripts 缺席且**推断**不需要——两条都写在蓝图里,不藏。

**12-22 fix(engine):约束解码两条 runner 把整条答案二次喂给 parser——上游 `respondConstrained` 只发 `result.text`**
- 改进了:`_runPipelinedConstrainedDecoding` 与 `_runLegacyConstrainedDecoding` 各自累积 `accumulatedTokens` 却从不排空,收尾的 `_flushResidualTokensAsync` 于是把**全部** token 重新 detokenize、再喂进同一对 `ThinkTagParser`/`ToolCallParser`;而这两个 parser 的 `consume` 是 `buffer.append` + drain、无前缀去重(`ThinkTagParser.swift` 的 `consume`),所以一条约束轮(语法 / `response_format` / guided)的整条答案在线面上出现两次。缺席的是排空、不是机制:同文件的 MLX 批量路(`_runInference`,批后 `accumulatedTokens = []`)与顺序约束路(`_runConstrainedDecoding`,批后同样排空)都按批清账,四条 runner 里恰这两条漏了。修法取上游既有形状、不自创:coreai-models `CoreAILanguageModel.respondConstrained` 只 `channel.send(.appendText(result.text))`、不持 token 累加器(`swift/Sources/CoreAILanguageModels/LanguageModel/CoreAILanguageModel.swift:562-567`,读于 `a264989c0`)——策略本就负责解码,`result.text` 即完整流。故两条 runner 删去累加,收尾调用只承担 parser 持有尾与 `.done` 帧。
- 证明:同会话闭环。`swift build` 绿(74.66s,只有既有 Hummingbird 弃用警告);`make test` 全量 **3950 tests / 696 suites passed**。**活体验收本会话做不到**:这三条路都在 `#if canImport(CoreAI)` + `@available(macOS 27)` 之后,本机启动日志原文 `CoreAI SDK present but platform < macOS 27 / iOS 27 — skipping CoreAI backend`,所以验证止于 grep→编译→逐行读,活体那一层是欠账,已记 open-items(关闭条件:macOS 27 主机上一次带 `response_format` 的 `/v1/chat/completions`,断言答案不重复出现)。
- 红门:本轮不新增门(冻结期)。「不重复」这条声称今天没有能在此主机变红的闸——`LegacyConstrainedDecodingStrategyTests` 是最近的家,但它只驱动策略、驱动不到 runner 的收尾;缺口与关闭条件同在 open-items。
- 账:活体验收的欠账、「不重复」今天无闸可红,两件都记 open-items,关闭条件写明在哪台机器上收。

**12-22 chore(upstream):pin 4ad907635→0566fdf77(七条逐条裁决);coreai-models 窗口四条裁决——两条 n/a、一条上游晚到、一条待定**
- 改进了:mlx-swift-lm 窗口 `4ad907635..0566fdf77` 七条逐条读毕。消费面命中两条:**#960**(ChatSession 把 `needsCheckpoint` 拆成 `supportsCheckpoint`/`needsCheckpoint`,新增 `canCheckpointPreamble`——「能裁剪到任意前缀的缓存改写一轮不需要 checkpoint,但仍记录 preamble」;本树四处构造 `ChatSession`(`LoadedModel`/`SessionPool`×2/`EngineInference`)且前缀记账是热路径,直接受益)、**#963**(`TopPSampler.sample` 与 `LogProbabilityDistribution.init` 把 float16 与 bfloat16 一并升到 float32 再采样;本树经 ChatSession 采样,是数值正确性)。消费面透明一条:**#903**(新增 `reportsModelLogits` 与 `process(logits:keepingInput:)`;本树不实现任何 `LogitsProcessor`、不传该旗,`processor == nil` 时逐字无操作)。n/a 四条:**#966**(NomicBert 位置/NTK;本树 embedder 是 `EmbedderRegistry.lfm2_embedding_350m`,非 Nomic)、**#964**(Reranker/Bert 标签;本树零 Reranker 消费,`grep -rl "Reranker\|rerank" Sources/` 为空)、**#946**(MLXDecisions 新产品;`Package.swift` 未依赖该产品,依赖图即判)、**#970**(Pixtral 单图免二次注意力掩码;本树注册表无 Pixtral/Mistral)。bump 后 `swift build` 绿、`make test` 全量绿、双 lockfile 同步(`scripts/resolved-sync.sh sync`,34 pins)、许可证清单按 bump 义务重跑(`scripts/collect-third-party-licenses.sh`,`rev 0566fdf778ca` 入账,`ThirdPartyNoticesTests` 16/16)。
- 改进了(coreai-models 轴,窗口 `4922098..a264989c0` 四条):**#670**(新 Swift 产品 `CoreAIDecisionModels` + `decision-runner`;本树零镜像、`Package.swift` 不依赖,且新增面今天没有消费者 ⇒ 拒,登记为具名拒绝)、**#668**(iOS 导出的 python 侧 + 其测试;本树无 python 导出消费 ⇒ n/a)、**#673**(`StreamingTextDecoder` 改为「按最后三个 U+FFFD 放行」;本树未镜像该文件——`grep -rn StreamingTextDecoder Sources/ Tests/` 只命中窗口日志一行——但同族行为在本树三份派生策略里,且上游那两条约束策略**自己也还是旧行为**(`PipelinedConstrainedDecodingStrategy.swift:265` 整段 `contains`、`ConstrainedDecodingStrategy.swift:202` 同),所以照「上游已有答案就消费、不自创本地变体」的规矩**不改本地**,只登记)、**#637**(llm-server 接受 `developer` 角色、未知角色 400;**本树早已把 `developer` 当指令角色**,`MessageBuilder.swift` 的 `instructionMessageRoles = ["system","developer"]`,且引的是 vllm 与 codex 而非上游——实测 `role:"developer"` → HTTP 200、按指令生效;但**未知角色本树放行**:实测 `role:"oracle"` 与 `role:""` 均 HTTP 200,而 sglang 用 `Literal[...]` 在边界拒(`sglang/python/sglang/srt/entrypoints/openai/protocol.py:768-775`)、上游 #637 拒成 400。三家判两高一低,记 open-items 待 owner 定,本轮不单方面改线面契约)。
- 证明:`bash scripts/upstream-drift.sh` 两轴归零(mlx-swift-lm `0 new ✓ 与基线同点`;coreai-models adopt 后同判),`make audit` 的 `resolved-sync.sh check` 报 `✅ resolved files in sync (34 pins)`。
- 红门:pin 句与 resolved 的一致性由 `DependencyPinStatementTests` 守(本会话该套 16/16 绿);`ThirdPartyNoticesTests` 的 pin 等值臂是 bump 义务的红门(本轮真的红过一次并照 AGENTS.md 的义务修好)。
- 账:裁决台账仍有**既存**红,不属本轮,且两行性质不同——`386653ac7`/`f254dd36a` 点的是同 15 条,即 12-20 推进去又**退回来**的 `dd9d655bc` 窗口(那些 commit 从未 ship,回退行 `39d4ca1b7 … 0/0` 就是它的记录);`a06f4b3ed` 是另一回事:一次真实前向 bump(`d8d2de27f..191bdfa76`,v0.1.21 出货的那个修订),23 条只点名 3 条,余 20 条无人写过裁决。前者是弃窗的记账,后者是 20 条真欠读。收尾与归属记 open-items。

**12-22 fix(wire):OpenAI 流式的失败帧改戴 error 信封——裸 `[diagnostic: …]` 行让 openai-python 抛 JSONDecodeError**
- 改进了:`/v1/chat/completions` 与 `/v1/completions` 的流式面把失败写成裸文本 `data:` 行,共 8 处(`[diagnostic: budget_truncated]`、`[diagnostic: engine_error …]`、`[diagnostic: stream_consumption_error …]`、`[SSEError: …]` ×5),而这根线上的 payload 在 OpenAI 契约上是 JSON。定罪仪器是规范客户端本身:openai-python 2.48.0 对一个预算截断的流式轮抛 `JSONDecodeError: Expecting value: line 1 column 2`,整轮丢失——一个照规范写、不欠我们任何东西的消费者,被我们自己的一行字打断;而 probe 56 用的脚本引擎从不产这个事件,所以它一直绿着(不变量 1:绿在错的理由上)。修法照两家参考的既有形状、不自创:vllm 把 `ErrorResponse` 序列化进帧再收尾(`vllm/entrypoints/openai/chat_completion/serving.py:455-464`),sglang `json.dumps({"error": …})` 同一形状(`sglang/python/sglang/srt/entrypoints/openai/serving_base.py:261-275`、`serving_chat.py:4560-4571`)。信封早有唯一的家(`AppError`;11-02 `3d0e542` 与 `GuardResult.appError` 的注释记着五处手搓 body 被收编的规矩),所以本轮是把流式面接回那个家而非新造一个:`response(from:context:)` 的 `error` 对象构造逐字抽为 `wireErrorObject()`,`wireErrorFrameBody()` 给出帧体,7 处改走 `yieldSSEError`。
  同轮清掉同一判决下的第二处不实:`.engineError` 之后引擎即止(核过 `EngineInference.swift` 全部 28 处 `.error` 产出点,无一处产出错误后还发内容事件——或紧跟 `finish()`/`return`,或是所在产出函数的最后一步),旧代码却继续走 settle 段、用 `stopReasonToString(nil) ?? "stop"` 补一个终态帧:**一次生成失败在线面上读作 `finish_reason:"stop"` 的正常完成**。现在失败帧即终点,与非流式面同判(那里同一事件是 `throw`,429/500 的映射照抄 `EngineBusySignal.isBusy`),失败轮不再被 settle 段落盘成一条答案——这与该函数既有早退形状一致(护栏拦截那条路本来就早退)。`.diagnostic`(预算截断)则直接下线:截断是规范自己的词,实测两面终态帧都报 `finish_reason:"length"`,标记只是它的第二拼写;另三面(Responses/Anthropic/非流式 chat)本就只记日志,本轮按同一家写下日志措辞(区分子因,原先流式面笼统记一句)。
- 证明:同会话闭环。修前红样(openai-python 2.48.0 → 本机 debug `serve`,`max_tokens:8` + 推理型提示):`RAISE JSONDecodeError`。修后同请求:`OK frames=9 finish='length'`,且同请求非流式面同为 `finish='length'`——两面同词,正是被删标记当初想说的全部。回归样:正常轮 `OK frames=26 finish='stop' content='OK'`;流式工具轮 `OK frames=43 finish='tool_calls'`、`get_weather {"city":"Paris"}` 逐字到达。路由面:`bash scripts/probes/run.sh 37` 48 passed / 0 failed(该探针有 CI 席、不需权重)。修法的边界也用最小 SSE 服务器对面测定过,而非推断:`data: [diagnostic: …]` → `JSONDecodeError`;`data: {"error":{…}}` → SDK 抛成自己的 `APIError`(即「说清原因」而非崩);缺 `[DONE]`、空 `choices`、`[DONE]` 后仍有帧三种都被容忍——所以只改必须改的那一件,终止符缺失不在本轮。
- 红门:`MiddlewareEnvelopeDisciplineTests` 两臂(该套件本就是「手搓 body 不再存在」的家)。① 行为臂:三种 `type` 各异的拒绝(`engineBusy` 429 / `contentPolicyViolation` 400 / `modelUnsupported` 400)经 `yieldSSEError` 上线,断言每帧 payload 可解析、`type`/`code`/`error_code` 精确、四个必填成员俱在、终止符紧随。② 扫描臂:`Sources/ocoreai` 内 `yieldSSERaw(` 的调用点除写入器自身外只允许携带 `SSE.doneMarker`,自带前提地板(读文件数 >100、终止符点 ≥2)。两臂红样已实跑:把标记放回去 → ① `the frame's payload is not a JSON error object … Frame was: data: [diagnostic: REDSAMPLE]`,② 点名 `Sources/ocoreai/Handlers/CompletionsHandler.swift: yieldSSERaw("[SSEError: REDSAMPLE]"…)`。全量 `make test` 3950 tests / 696 suites passed;`make format-check` 过(603.0.0 pin)。
- 账:内容护栏在**活**流上的拦截本轮未实测——护栏只由真实引擎启动安装,活体端到端是 probe 50,未跑;对它的保证来自行为臂里那条 `contentPolicyViolation` 与 7 处同源改写。`/v1/messages` 与 `/v1/responses` 两面本就不产裸行(各自 `.diagnostic` 只记日志),未改;帧体只造 OpenAI 包装,理由写在 `wireErrorFrameBody()` 注释里。失败轮不再落盘是本轮的行为变化,已如实记于此,不假装无感。

**12-21 fix(gui):首启屏与模型页搜索按钮的 VoiceOver 缺陷同轮修复——shell 根标签补 `.contain`、按钮恒定「搜索中…」改「搜索」**
- 改进了:空态走查在真人仪器(`scripts/drive-gui.sh`)下逮到两处首屏 AX 缺陷。① 模型页搜索按钮的 `accessibilityLabel` 恒为「搜索中…」,从未搜索也这样宣读;② 首启流程整屏对 AX 客户端不存在——`OcoreaiShellView` 根上的裸 `.accessibilityLabel("ocoreai")`(无 `.accessibilityElement`)把其下每个叶子的文本替换成该标签,首启屏宣读为四段「ocoreai」+两个无名按钮,System Events 只见窗控 3 钮 1 文。这正是 open-items 12-18 round 3 记过的机制(`label` without `element`)以未审形状活在 shell 根上。首启与快载屏是陌生人的第一眼,随发现随修(HIG duty,invariant 2)。同轮顺手:Qwen4 快载卡 12-20 欠账走查收账。
- 证明:同会话仪器闭环。修前红样 `build/drive-evidence/tree-snapshot-195402.txt:58` = `AXButton |搜索中…|`(未搜索);首启盲树 `tree-snapshot-202401.txt`(12 行 chrome-only,两条启动路径同形)。修后同仪器:首启屏宣读真实内容(`tree-snapshot-220109.txt`:`开始设置`/描述/`下载并开始`/`选择其他模型`),`drive-gui-ax press 选择其他模型` 返回 `PRESS_OK` 且 bypass 生效进主 UI;空态模型页七张快载卡全可读,欠账行 `tree-snapshot-220504.txt:76-78` = `Qwen4-35B-A3B-oQ4e-mtp` · `自投机 MTP · ~35.2 GB` · 带名加载钮;正常启动回归样 `tree-snapshot-221107.txt:59` = `AXButton |搜索|`、五张就绪卡与编辑钮俱在。bundle 二进制 serve 探针对答字节精确(`'coexist-1221-ok'`,与 90.7 GB→86.4 GB oMLX 常驻共存),在装 app 已刷至本构建(旧包备份 `~/ocoreai-app-backups/ocoreai-1220.app`)。
- 红门:`LocaleTableCompletenessTests` 实跑 9/9(双语表键集精确相等,新键 `ModelSearch.Action` 缺表即红);GUI 树面无门座位(open-items § GUI e2e 系仪器行,新增门冻结中),两处红样以本条所引 tree 行号为冻结凭证。
- 账:v0.1.21 `defaultEntry` 实测已是 LFM3 eval baseline(`git show` 读点),open-items 该行「陌生人装到 gemma 794s 首屏」的已发布半边就此收账;CGEvent 坐标点击在首启屏未触发按钮(两次,原因未定),`drive-gui.sh` 仍无 `click` 命令——门冻结中不动工具面,记仪器事实于此。

**12-21 fix(engine):coreai-models `+38` 窗口整读落地——7 项移植、3 项点名拒绝/延期、轴采纳至 `4922098`**
- 改进了:owner 问「正确使用最新的 mlx-swift-lm 和 coreai-models 吗」。实测两轴均已是最新点(lm pin `4ad907635` == GitHub API HEAD;coreai 镜像 HEAD `4922098` == API HEAD),窗口 `23d84e4..4922098` 逐条裁决并采纳。7 项移植中最大者 #640:模型吐 `-9.9e999` 作工具参数时 `JSONSerialization` 抛 ObjC 不可捕获异常,整个 server 进程死——`finiteJSON` 把超范围小数留成字符串,交给 schema 拒绝;#635 把 lane 能力拒绝(seed/includeLogits/forcedContinuation)从 500 改判 400 `invalid_request_error`(线面不再谎称服务器坏了);#506 中途分叉回退到共享前缀而非整段重置 KV;#602 解除 2–4 state 上限,六态混合模型(conv/recurrent/PLE)可加载;#624 Wan transformer 以 `expectFrequentReshapes` 加载,ANE 有 regions 时扩散不再必挂;#620 chunked prefill 后等待分块写再读状态;#613 约束生成走 `prefill()` 吃到 prefill-graph 与分块分支。
- 证明:同会话验证——增量 `Build complete!`;门禁三套件实跑 `23 tests in 3 suites passed`(`ToolCallFloatOverflowTests` 红样 `-9.9e999`→`"-inf"` 存活、有限参数字节不动;`SeededSamplingTests` 断 400;`Pip5PrefixClampTests` 分叉路由;两条 CoreAI seed 用例座位 macOS-27,本机如实跳过)。裁决全文 `coreai-fork-window-log.md § Window read 12-21`;拒绝/延期三条各点名堵点入 `open-items.md`(#628 n-gram 运行时未移植、#601 缺 `weightBytes` 面、#580 待推理模型复现)。
- 红门:`ToolCallFloatOverflowTests`(inf 参数回归即红=进程死);`SeededSamplingTests` 的 400 断言;`Pip5PrefixClampTests` 路由;`make drift` coreai 轴读 `0 new`(基线已推 `23d84e4→4922098`)。
- 账:mlx 配对台账两条历史集(3/23、10/25)仍红,系 `befb2c30` 已声明的逐条点名积压,非最新性缺口;本文件三条「12-31」heading 与其 commit 实日期(12-21)相悖,系 heading 记法违反本页「以 git 为准」自规,留 owner 裁一次性改期。

**12-31 fix(engine):coreai-models #568 移植到 vanilla 解码策略——流式增量改按 Unicode scalar 比对**
- 改进了:上游审计(「正确使用 coreai-models 吗」)在 drift 窗口里逮到一处 fork 不对称:constrained/pipelined 两份 fork 早已带 scalar 前缀修复(#613 渠道),vanilla fork 停在 Character 级 diff——合并进上一字素的 token(ZWJ emoji、`\r\n` 的 `\n`、组合符)落进 `emittable != pendingText` 分支整段重发(cluster 模型复现:`line1\r` → `line1\rline1\r\n…`)。CoreAI 后端流式输出在 emoji/组合符/`\r\n` 上重复或丢字符,属数据完整性缺陷,随手修。
- 证明:同会话先以 cluster 感知模型复现旧缺陷、验证新逻辑(三 corpus 全等);`VanillaStreamingDeltaTests` 上游语料 + `\r\n` 对,座位 macOS-27(xcode-27 CI 腿实跑,与 #248 座位同规);窗口裁决与 #597 的 n/a 判定(其改动文件本树未 fork,策略全量重解码 + `flushTrailingText`,两缺陷形状均不在本树)记 `coreai-fork-window-log.md § Window read 12-31`。
- 红门:`VanillaStreamingDeltaTests`(增量重发回归即红);`make drift` 读点已戳 `e0be0c0`。
- 账:窗口余量(#628 Qwen4-bundle、cacd309、5ace3ca 等 llm-server/bundle 层提交)照记 drift,下轮窗口读;无本树行为主张悬空。

**12-31 feat(engine):`response_format`×`tools[]` 改为 or-form structural tag 双臂——答案轮的工具调用禁令解除**
- 改进了:owner 指令(12-31)「用 LFM3-1.7B 就能把 ocoreai 做好」直指记分板唯一稳定红区。json 三题(`json-object-closes`/`json-schema-report`/`json-two-integers-closes`)历史全红,根因是 `buildGrammarSchema` 双通道单挑:声明 tools 又要求 JSON 的轮次里,文法禁 tool call,模型只能编造(10-24 §7、12-12 四臂实测)。判决由 ~/references 现 HEAD 精读改判:sglang 对 auto+`response_format` 已合成 OrFormat(json_answer, tool_calls) structural tag(`serving_chat.py:3285`、`function_call_parser.py:714`),12-14 的「两个头部实现都单挑」parity 前提已被其上游推翻。机制本家已建而未接线:上游 `GrammarConstraint.init(structuralTag:)`、本家 vendored shim `xgrammar_compile_structural_tag`(`xgrammar_c_bridge.cpp:154`)、`ConstraintKind` 分种缓存,全部就位、零调用者。落地:双通道无 demand ⇒ 编译 `or[caller-schema, tool-envelope]` 单文法(`grammarTagString`);约束缓存按 `json:`/`tag:` 分键防混叠;关闭 reserve 逐臂估算取最大;CoreAI 约束腿同吃 tag,vendored xgrammar 0.2.2 的 `OrFormat` 实锤;FM 原生腿取答案臂(模板自路由调用)。disclosure(`structured_output` tier 行 + `/v1/capabilities`)从「single-pass,工具不能先跑」翻为组成契约 + next-turn 承诺。
- 证明:同机 vendored xgrammar 对 tag 实编译绿(`LoadedModelTests` 新用例,精确键形断言);GrammarSchema+Capability 面 66/66(tag 双臂逐元素、source 分类防混叠、伪装 root 不误判);probe 54 4/4(§2 臂完整性 + §2c demanded 双臂必调起 = 调用臂可生成、免模型判定);probe 12 10 绿 0 红 + §7 xfail-open 如实记账,控制臂把判定缺口钉进记录:envelope-only 3/3 发起调用(能力在),tag 轮 LFM3 3/3 直接作答(选择不立)。LFM3 板载三题照红(42/45 不变)——本轮增量是 wire 不再说谎、引擎不再禁止接地路径;板载分数增量等 checkpoint 判定或 per-iteration 强制裁决(§ Open)。or 臂序对采样无语义(mask 取首 token 并集),不是行为杠杆,别在臂序上再花轮次。
- 红门:tag 双臂形状与 `GrammarSchemaSource` 分类回归即红(单挑回归、缓存混叠、FM 腿吃错臂);disclosure 行 marker 诚实门;probe 54 §2(答案必须是可解析臂之一,fenced/散文即红)+ §2c(demanded 必调起);probe 12 §6 答案通道 3/3 保持。
- 账:open-items「fix waits consumer」裁决由 owner LFM3 指令收账落地;残红如实记为 checkpoint 判定缺口(能力 2/2、选择 0/3 成对留档),强制路径(迭代 1 envelope-only、末轮 caller schema)作为待裁决行留在 § Open。

**12-31 feat(engine,gui):Qwen4 支持落地——pin 推进 4ad907635,构建/发布腿迁 GA `xcode-27` 标签,MTP 注册改自动发现**
- 改进了:owner 指令(12-20)「GUI 与 iOS 支持好 Qwen3.8-Flash-Next 与 Qwen4-35B-A3B」。三天前对「等上游改形状」的记录被一次五分钟外部查证推翻:GitHub 已有 GA 的 `xcode-27` runner 标签(actions/runner-images#15397),与本机日常装机和上游维护者同为 Xcode 27.2 编译器(Build & Test 矩阵、App Store trait、iOS compile、Release DMG 五条腿迁入;smoke serve 与 wire probes 37-39 随座迁移;macos-26 座位携重开条件退役)。pin 由此推进 `4ad907635`(携 #870 Qwen4 MoE 与 #951/#643/#906 等 29 提交窗口;窗内两条先前未点名的已逐条裁决:#958 rope_scaling 修正触 Qwen2/Qwen3MoE 两类,本树卡片与基线板载的 model_type(`qwen4_*→Qwen4ExpModel`、`qwen3_8_moe→Qwen35MoEModel`、LFM2/LFM3、Gemma4)不属其列,随 pin 被动受益、消费面无动作;#945 OneJev 决策模型落 MLXDecisions 产品,`Package.swift` 未依赖该产品,n/a)。引擎侧:`pureMTPDrafterSelection` 放行 qwen4 家族;上游 trampoline 自动发现 drafter(旧 `…MTPRegistration.register()` 已 deprecated no-op),EnginePool 注册 Task 删除。界面侧:快速加载卡新增 `mlx-community/Qwen4-35B-A3B-oQ4e-mtp`(体积 ~35.2 GB 为 hub tree 实测,双语);Qwen3.8-Flash-Next 有意不进新手卡——其 `Jundot/…-oQ4h-ngram-mtp` 量化实测 178 GB(43 shards),新手空态不该导向该下载,按 id 加载且本机日日活跑。
- 证明:分支全量 CI 五腿全绿(run 50661048181,12-21:Build & Test/App Store/iOS/双 ubuntu 全 success,迁移的 seat 逐条 executed);两次 26.6 判决实验(run 50643312424 @`3e0795833`、50651779968 的腿)region-checker ×9 同根,坐实「无可逃中间修订」为实测而非推断;xcode-27 腿在 `4ad907635` 上 3939/3939(唯一红为本仓许可证 bump 义务,已修)。本地新面 44/44 + 38/38 绿(qwen4 注册表断言、qwen4 目录用例、双语下限 7)。上游报告定稿 `docs/agent/region-checker-upstream-report.md`(其 self-hosted CI=27.2 实锤:其绿从未测过 26.x)。
- 红门:xcode-27 五腿即 pin/发布门;`qwen4_exp`/`qwen4_moe`/`qwen4_moe_text` 注册表断言(自动发现回归即红);locale 下限 7;qwen4 目录参数化用例。
- 账:「等外部」三日停摆由每日证伪纪律收账(improvement contract 12-21,记忆);活体验收欠账照记 open-items——eval 记分板两行(Qwen4/Flash-Next 任务成功)、MTP tok/s 对照、GUI AX 走查、与 oMLX 常驻的 RAM 共存实测;Flash-Next 卡的取舍一行可翻(注释在 `ModelManager.recommendedModels`)。

**12-20 fix(test):定时红家族按本分重播——墙钟上界换成结构判定 + 挂起上限,不再拿唤醒延迟当门**
- 改进了:全量套件下 `MCPStderrDiagnosisTests` 以 6.387s 穿透 `elapsed < 6.0`——这不是仪器故障也不是「争用噪声」,是 11-27 登记、12-01 定罪过两次的同一族:墙钟上界复述的是唤醒延迟,而池饥饿让任何固定上界必穿(12-01 CI 实测量 6.271/6.422 对 `< 5.0`,当日 owner 裁「无红样复现不提预算,提预算是藏声称」;今天即红样复现)。三处按家族条目自己开出的处方修(时钟缝或 reseed,保序判定,不收宽数字):`releasedWhenLoadFinishes` 的序判定本来就是「正常返回 ⇒ 120s 截止没响过」,删 `<5.0` 留下界;`deadlineStillHonored` 的「到点即拒」由「窗口自己的错误抵达」承载,删 `<5.0` 留 `>= 0.9` 早火闸;MCP 臂同理留 `seconds == 2` + `>= 1.9`(饥饿只会拉长 elapsed,下界永不误报)。never-cut 形状改由 swift-testing 原生 `.timeLimit` 挂起上限接住(2/3 分钟,高于在-suite 实测最差唤醒尾 55s、且臂 1 的上限高于其 120s 产品窗口让产品的结构红先到)。附带查实:捆绑的 swift-testing 里 `.timeLimit` 只收分钟、且 trait 须写在测试名之后(`.seconds/.milliseconds` 被标 unavailable)。
- 证明:红样三发全部指名——早火手术(MCP 切在 0.1s)→ `✘ cut fired before its 2s bound, measured 0.159s`;EnginePool 立即拒手术 → 臂 1 「Caught error: still loading」(事件驱动断言逮到截止驱动)、臂 4 「✘ progress」(测量载荷断言逮到无窗口即拒);never-cut 手术(截止永不响)→ `✘ Time limit was exceeded: 120.000 seconds`(挂起变指名红,不再永挂)。复原后全量 3939/694 绿——同一批臂在全并发负载下不再可穿,因为它们已不再断言唤醒延迟。
- 红门:三处结构性断言 + 挂起上限即门(全部红样在本会话实测,见上);家族里未定罪的 `SleepSteerWake`/`EngineBusyAdmission` 按「无红样不动」留在 open-items。
- 账:同日发布线两枚 v 号——v0.1.20 被 region-checker 红消耗(判决实验:pin 回退后 CI 转绿 ⇒ 窗口形状触发,非 runner 工具链漂移),v0.1.21 于绿 HEAD 打标推送、发布 leg 在 CI;`make test` 本地全量不是 CI 同构门(编译器面不同),发布前置改记「CI-绿-at-HEAD」。

**12-20 chore(upstream):pin 回退 191bdfa76——CI 判了 dd9d655bc,v0.1.20 被红消耗**
- 改进了:发布车道首跑(tag push→CI tag leg)被 CI 判红,macOS-26 三条 leg 同一根因:region-isolation 检查器在 `ChatSession.swift:1483`(upstream 11-02 老行、旧 pin 内同样存在)crash(`Please file a bug`);红起点精确等于 386653ac(pin bump 提交),触发量是窗口内 #801/#928/#856 对同文件的上下文改动。本地 3939/694 全绿与装机活验都救不了 CI 的不同编译器版本——「没跑的闸不是绿」今天以发布车道的形式兑现。按 bump 协议回退到最后一个 CI 绿 pin 191bdfa76,`make audit` 双锁全对,消费面 388 测试/89 套全绿。
- 证明:三条 CI 红同(`gh run view 50587293661 --log-failed`:`ChatSession.swift:1483:20` region 检查器 + `error: cancelled`,App Store trait/Build & Test/iOS compile 同根);回退后本机 `swift build` 绿 + `FILTER='DependencyPin|Engine|Chat|Parser|MTP|Speculat|KV|Prefix'` 388/89 绿。v0.1.20 的 tag 已推、其 leg 已红,按 ship.sh 规则该号不回收,下一个号 v0.1.21 待 CI 绿。
- 红门:CI 的 macos-26 三条 leg 即门——本条的验收就是回退后的 main run 转绿,不绿即回退未完成。
- 账:dd9d655bc 的 25 提交窗口(MTP 计数 #923、cache 迁移 #801、checkpoint #928、pipeline 并行 #856)blocked,重开条件记 open-items;upstream issue 走查重后以最小复现提交(编译器 bug,非我们的代码形状,错误文本自证);386653ac 篇的 `make test-ci` 声称在 CI runner 编译器上不成立——test-ci 与 CI 的编译器面差异记 open-items。

**12-20 fix(wire):`/v1/models` 的草稿检查点自报 `capabilities:["drafter"]`——`data[0]` 客户端不再需要自行避雷**
- 改进了:12-15 实机定罪时线面同样在案(MTP 草稿以 `state:"ready"` 排列表内、harness 取 `data[0]` 踩中无答题产物),12-15 只修了 GUI picker 一档,`/v1/models` 一直没说话。本轮补上线面一档:判决仍是一个家(`ModelStore.isDrafterOnlyArtifact`,读检查点自身的 `model_type`),行挂在 embedder 已开出的 `capabilities` 轴上,标准客户端据此跳过、无需学一张 `model_type` 表。`state` 语义不动(12-09 规则原样:只有观测过的拒绝才说 `unsupported`),普通检查点无 `capabilities` 键(缺席=对话)。同轮修一个被新门逮到的潜伏竞态:`ModelsWireShapeTests` 折叠臂两处求值读盘的全局 `canonicalContextLength`(经 `readyWeightsDir` 走进程全局模型根),与新套件并发时回填臂读到 nil 翻红;该臂对象是折叠判定而非窗口真数,改用哨兵值后盘无关,真实窗口仍由路由行与活探针面负责。
- 证明:装机活验(release `serve` + curl,空闲端口):`mlx-community/Qwen3.6-35B-A3B-MTP-4bit` 行 `capabilities:["drafter"]`——且它正是 `data[0]`,12-15 的形状原样复现、这次带标签;LFM3/gemma/Qwen3.6 三个对话行无此键;`LFM2.5-Embedding-350M` 保持 `["embed"]`,两轴共存。
- 红门:`ModelsWireArtifactDisclosureTests`(进程内完整路由、租约根上的两枚伪造产物、精确值,臂自带「伪行必须在列」前提)随每 `make test` 跑;红样:撤路由标签 → `✘ drafter["capabilities"]…`(该臂指名),复原即绿;合跑 `Models|ChatEmbedderGate|V1EndpointCatalog` 30 测试 ×3 绿、`Models|ModelStore|Embed|Endpoint|CoreAIModelId` 162/32 全绿、shape 套件单跑 2/2 绿。
- 账:遵守冻结——复用既有测试面,针对性套件只因两处既有之家均声明引擎无关/盘无关而立项;probe 53 的探测阶梯不动(标签让它更便宜,不是它的替代)。同轮装机(旧 bundle 备份于 `/Applications/ocoreai.app.bak-20261220-1352`):装机产物自身在 :8100 起 auto serve lane 活验 `data[0]` 带标签,随后 OpenClaw 2026.12.5 × 装机副本楔子轮三turn 完成(出生序列+身份落盘+任务),判定文件 BYTES-EXACT,服务端日志记 caller-owned `exec`/`read` 与跨轮前缀缓存(`upstreamCached=38784`);LFM3 对 BOOTSTRAP 的「请求优先」条款首轮未遵循(答了出生问卷),属模型层,检验场是记分板。serve lane 已拆,机器回到无常驻状态。

**12-20 chore(upstream):mlx-swift-lm pin 追平 origin/main——25 个提交,消费面三重全绿**
- 改进了:owner 问「有使用最新的 mlx-swift-lm 吗」——当时没有,pin 落后 25 提交(191bdfa76,12-12 → dd9d655b,12-18,api.github.com 权威 + 镜像树一致)。窗口审计:打到我方消费面的为 #923(MTP 计数语义)、#801/#928(ChatSession checkpoint/cache)、#916(受约束轮采样透传)、#908(ChunkedKVCache)、#921(配置期 throw);我方 ChatSession 27 文件/MLXLanguageModel 8/MTP 2,`$defs` 不消费,CXGrammar 自有 vendored(#749 不触及),qwen35-MTP 模型文件与注册窗口内 diff 为空。按协议 bump 后装机副本活验。顺带两项定罪:① `_lib.sh` 默认臂沿用 `data.0.id`,而 MTP 草稿检查点以 `ready` 排列表首、chat 诚实 400(12-09 既有记录)——首轮 6/6 探针红即此因,改判为 probe-53 已立的「候选经探测才可信」阶梯(首个应答 1-token 轮者当选;复跑跳过草稿、选入 LFM3、28/0 绿);② 注册表自 12-16 起红(8 棵新克隆树无行),各按 README 身份段落手写落行、不带裁决,`make audit` 自 12-16 以来首次全绿。pin 注释记录本机镜像事实:判决实验(回退旧 pin→checkout 回 191bdfa)证明镜像按 pin 检出、非跟随克隆树 HEAD——历史产物从未被镜像污染。
- 证明:`make audit` RC=0(resolved-sync 逮住实验残留并自愈;registry-coverage OK);`make test FILTER='DependencyPin|Engine|Constrain|Guided|Tool|Parser|MTP|KV|Prefix|Chat|Speculat'` → 1067 tests/227 suites passed(含 pin 门「Package.swift says what it pins」与消费面臂「10 sites / 5 APIs」);装机探针:01 前缀账 28/0、11 工具投递 19/0、12 json-mode 9/0(known-open 1)、13 anthropic-tool 40/0、38 reasoning 诚实 11/0。32-prompt-byte 两红按仪器本分记 open-items(字节确定性本身未倒:各 shape 3 boots `distinct promptHash=1`;红是其自前提检查——每 boot 只录到 4 条中 2 条 margin-probe 行,位置映射位移)。
- 红门:`make audit` 双腿(registry-coverage、resolved-sync)即门——本轮它们各逮到一次真红;1067 测试随每 `make test` 面跑;探针阶梯的活复验面是 `scripts/probes/run.sh 01`(默认臂)。
- 账:MTP 遥测数字下次复测须按 #923 新计数语义披露;probe-32 新旧二进制判别留给下一轮(复现命令在其 open-items 行)。

**12-19 fix(gui):重开会话真正回到正文——恢复与续聊打通,picker 绑定会话模型**
- 改进了:装机副本实测(owner 日常路线,仪表盘→聊天):聊天页在 8 条既存消息上显示「开始对话」空态——恢复只挂在 `SessionManager.load()`,而它唯一调用者是会话页 `.task`,启动后不访问会话页就永不发生;按选项式恢复同样死:transcript 加载只挂在 ChatView 的 `.onChange(selectedSession)`,按选项发生在会话页、ChatView 已卸载,观察者永不触发(23:10 实测:PRESS_OK 出摘要面板,切回聊天仍是空态)。同根还挖出分叉缺陷:picker 在 `.task` 默认取列表首项,与恢复会话的 `activeModelId` 不一致,恢复后 model-change 走 `onModelChanged` 建新会话、把续聊悄悄分叉;`ensureSession`/模型切换/worktree 三个建会话点都不写恢复台账,启动总恢复到旧会话(DB 现存 9 个零消息会话;机制在切换即建会话,归因属推断)。修复按「副作用在声明处被门控」:`selectSession` 自身 `await reloadSession`(worktree 创建同例);ChatView `.task` 调 `ensureRestored()`(每进程一次,引擎未就绪则下次显示重试),picker 恒先取绑定 transcript 的模型(`activeModelId`→列表首→引擎默认,一个梯子),transcript 已绑定该会话时 restore 跳过重载;三个建会话点 `adoptActiveSession` 跟写台账;删除 ChatView 的死观察者。
- 证明:装机直装直验(drive-gui + AX,树在 `build/drive-evidence/`):启动直路聊天→7189 全 8 条渲染(tree-snapshot-233453);会话页 PRESS_OK 按 7188→切聊天→换成其 2 条;恢复后续轮 `TURN_DONE waited=15`,行 44493/44494 落 `session_id=7188`,`sessions WHERE id>7189`=0(无分叉);`AXMenuButton |模型选择器|`=会话自身模型 gemma。`make test FILTER='ChatState|Session|Transcript|EmptyTurn|Composer|FirstRun|ChatEmbedderGate'` → 307 tests/65 suites passed;新臂 `FILTER='SessionResume'` 1/1。
- 红门:`SessionResumeLedgerTests`(adopt 精确写注入的 SettingsStore;不在列表的 id 不伪造 selectedSession)随每 `make test` 跑;视图接线面(`ensureRestored` 时机、picker 梯子、selectSession 重载)的活复验面是 `scripts/gui-features/session-resume.md` 驱动的路线(instrument,非 gate,遵 12-19 冻结:不新增 gate)。
- 账:GUI 验收以 owner 在真实任务里完成为准(12-18 裁决);本轮以装机副本驱动三条路线代验,owner 下次使用即外部触点。

**12-19 fix(gui):被拒的工具轮不再无词静默——工具卡命名的是意图,不是结果**
- 改进了:装机副本上驱动拒绝路径(`drive-gui.sh`,批准横幅按「拒绝」)定罪:工具层正确不执行(目标文件不存在),引擎把拒绝转述给模型的合同文本也诚实(`toolRecoveryText` 的 denied 分支:「NOT executed. NOTHING was created…」),但当小检查点在拒绝后的收尾轮返回空文本时,transcript 以 `write_file` 卡为最后一个 part 结束,**无任何词、无出路**——会话行 44492 实证:content=卡文本,无最终回答(对照同晚 write-99 轮拒绝后模型续答 DONE,证实非确定性发生在模型收尾,而 UI 对「有卡无句」的形状按旧规则『cards speak for themselves』放行,沉默被渲染成完成)。修复在终词规则一个家:`appendingEmptyTurnWordIfNeeded` 的 body 判定去掉 `.toolCall`(只认 `.text`;budget 徽标继续自净),卡-only 收尾同样落 `emptyTurn` 词(「本轮模型没有产生回答」,双表早已备有);词移到回退卡注入之后,保证词恒为收束位。恢复路(`fromMessageModel`)同规则,对 `tool_calls` 非空的结构化卡-only 行重开带词(单测臂;同晚实测:44492 属伪调用文本行,按 `.text` 不受此规则作用,见本篇账行,原「旧存卡-only 行重开也带词」的表述过宽,已收窄)。勘查同轮记录:失败→恢复环在装机副本实测通过(`FAILSEEN=yes`,APPROVAL_PRESSED,恢复命令执行);另见一轮无工具调用而宣称 `DENYRESULT=executed`(无横幅、无 sandboxd 行、无产物、无卡)——既有 `toolActionDirective` 已含「声称动作须有工具结果」条款仍被 1.7B 检查点越过,属模型层,检验场是记分板,不在本轮加码。
- 证明:`make test FILTER='EmptyTurn'` 18/18(新臂 [card]→[card,.emptyTurn] 与 [card,text] 不动臂);`FILTER='ChatState|Transcript|EmptyTurn|ChatEmbedderGate|FirstRun'` 162/162;红样:谓词回退旧规则 → `✘ out == [card, .emptyTurn]`(EmptyTurnTerminalStateTests.swift:93),恢复即绿。DB 定罪链 `~/Library/Application Support/ocoreai/data/ocoreai.sqlite` 44491/44492 行;UI 静默证据 `build/drive-evidence/tree-turn-192627.txt`。
- 红门:`EmptyTurnWordRuleTests` 两臂(card-only 必须带词、card+text 必须不带)随每 `make test` 跑;回归(把 `.toolCall` 放回 body)本轮已实测变红。
- 账(12-19 深夜已执行,原计划:装到日常副本后走恢复路复验):结果与本篇「重开也带词」的宣称不符——重开 7189,44492 渲染为裸文本气泡、无词(`grep -c 本轮模型没有产生回答` = 0,tree-snapshot-233453)。根因:该行 `tool_calls=''`、content 本身即伪调用文本(`write_file{content: "57", …}`,`parseToolCalls` 不识别 Lua 式语法),live 与恢复两路都按 `.text` 计——模型确有输出,只是输出长得像卡;终词规则对其不启动是正确的。本篇两臂门(card-only/card+text,均结构化 `.toolCall` part)绿不受影响;「旧存卡-only 行重开也带词」的宣称仅对 `tool_calls` 非空的行成立(代码路径+单测臂,无 live 结构化卡-only 行可复验,不称已验)。伪调用文本形状的诚实面属模型层,同本篇 `DENYRESULT=executed` 勘查同一裁决(检验场是记分板),残余风险记 `docs/agent/open-items.md`。复验曾被同晚 resume 缺陷阻塞(重开不进正文),该缺陷见本篇上一条修复,复验在其上完成。

**12-19 docs(rules):owner 裁决落进注入层——冻结的是低价值工作队列,不是修复产品缺陷的权利**
- 改进了:root § Adoption 的冻结条文按 owner 12-19 裁决重写(CLAUDE.md 是 `AGENTS.md` 的 symlink,两名一名实一致,`ls -la` 亲验)。四条:① 安全、隐私、数据完整性、崩溃与核心正确性缺陷不受任何冻结束缚,确认事实与根因后当轮最小修复并验证,不排队、不等解冻;② 缺陷即修非盲改——暂不能修或验证不了的,先取合理缓解,剩余风险与验证条件记 `docs/agent/open-items.md`;③ 缺陷所需的回归测试属于缺陷修复本身,不受 Gate Freeze 阻止,优先复用现有测试,确无合身者才加针对性测试;④ 无需求的功能扩张、无需求的架构改造、文档润色、独立工程管理项目继续冻结——工程管理服务于产品,不得反过来限制产品纠错。12-18 红线(owner 是日常消费者、GUI core loop、wedge 轮不得抢占)原样保留。同轮顺带下线死锚 `(record: open-items § GUI RED)`:open-items 无该名小节(`grep -n "GUI RED"` = 0 hits),aea7f3a5 写下的引用落地即悬空。
- 证明:改前 `grep -n "GUI RED" docs/agent/open-items.md` 0 hits、`ls -la CLAUDE.md` → `CLAUDE.md -> AGENTS.md`;裁决本身是 owner 12-19 原话,同一 session 记录。owner 令本轮不再启动规则审计——未新增任何 prose-shape 门。
- 红门:无新门,且如实记录:这是文本级裁决,没有机器门为它续航;它的检验场是下一轮——缺陷是否仍被排队,由 owner 直接使用直接可见。
- 账:owner 同令「文档调整后回到实际开发」——本条即该轮的工程管理部分,随裁决提交。

**12-19 fix(gui):装机副本追上了仓库——首启有出路、仪表盘不再伪造 0 ms、健康条不再向中文 VoiceOver 念英文**
- 改进了:`/Applications/ocoreai.app` 的二进制停在 12-16,12-18 五连修(ghost 答案、假「已中断」、仪表盘 3× 复读)从未到达 owner 的日常副本(实测 `kMDItemLastUsedDate` 今晨仍在读它,活 AX 树仍是定罪前的形状)。经 delivery 路线重建并安装。随后在同一条装机副本上定罪并修掉三处 HEAD 仍有的缺陷:① `DashboardView` 健康条 `.accessibilityLabel("System status: …")` 硬编码英文——中文 VoiceOver 念出 "System status: 系统在线";`StringKey.systemStatusLabel` 双表落地,这是全树唯一一处字面量 a11y 前缀(`git grep 'accessibilityLabel("[A-Za-z]'` = 0)。② TTFT/TTFB 与推理平均在没有任何一轮完成时印 `0 ms`/`0 0 ms`——没有样本与测得 0 是两件事(不变量 2),首样本前打「—」/省略。③ 首启 loading/verifying 相的出路(收编上一 session 未提交的 `bypass()` 跳过按钮 WIP,副本标点转全角)。
- 证明:装机副本活 AX 树前后对照——前:每指标 2–3 份、"系统信息" ×6 吞徽章、"首字延迟: 0 ms";后:指标各 1 份、徽章自读、「系统状态: 系统在线」、「首字延迟: —」、「推理数: 0」无伪零。真任务两轮跑通:`TURN_DONE waited=18 APPROVAL_PRESSED`,产物 `/tmp/x.txt` = `3432 0a`、`3737 0a` 逐字节准确,答案 `DONE`,无「已中断」。`make test FILTER='LocaleResolutionTests|FirstRun|Dashboard|MetricTile'` 38+23+7 全绿;红样:守卫行 revert 后新扫描点名变红。`make release` 过 R1 产物判定(核过 otool 无 CoreAI 依赖),`build-app.sh` 落 bundle。
- 红门:`DashboardHealthHonestyTests.absenceIsStatedNotFabricated`(两处 tile 守卫 + 无伪零均值 + 本地化前缀,并以 tile 数 ≥9 给扫描自己兜底);locale 完备性扫描自动钉新键双表。
- 账:首启跳过按钮未做活复验——需要全新首启状态,不动 owner 本机状态;机制由 FirstRun 套件钉住,外观待 owner 下次首遇。`drive-gui.sh` 的 turn 判定 grep 首行(`FOCUS_OK` 恒占首行)导致成功轮也 exit 1,原地改为全文判定(该仪表是上一 session 未提交工具,本次未随提交)。装机走的手工 `ditto`(既有 `install.sh` 面向 GitHub DMG,本机路线无脚本——已记在此,暂不建)。

**12-19 docs(rules):注入层的冻结条文不再与 owner 裁决相反;CONTRIBUTING 的死 `--filter` 把手从此会红**
- 改进了:规则层三处「条文与事实分家」。① `docs/agent/open-items.md` § GUI RED 记录「Root updated: 12-18 adjudication」,但 root 从未收到该行(`git log -S` 于 `AGENTS.md` = 0 hits,文件 mtime 12-16)——每个 session 注入的仍是未经 12-18 裁决的 12-05 冻结文本,注入规则与 owner 现行指令相反;root § Adoption 现载明后继指令:冻结圈住的是队列不是缺陷,owner 是日常消费者,GUI core loop 是红线,wedge 轮不得抢占。② CONTRIBUTING 的 Testing 表以「valid `--filter` targets」教新人,8 例中 5 例匹配零 suite(`GuidedGenerationIntegrationTests` 连文件都不存在;其余 4 例是文件 basename,suite 类型另有名)——正是 `scripts/audit-gate-citations.sh` 自己记录的 vacuous green(`--filter` 匹配不到任何 suite 时 exit 0),只是 CONTRIBUTING 不在该审计的阅读清单里。表例换成同 session 验证过的真实 suite 类型,并把审计扩到 CONTRIBUTING.md(扩前先采样:red——旧表 5 名逐一点名)。③ CONTRIBUTING 命令块教裸 `swift test --enable-code-coverage`,而 root 与 `build-gate-reality.md` 都定罪裸跑在中途死掉且无 summary(MLX 找不到 shader payload);命令块与 Quick Start 一并指向 `make test` / `make test-clt`。另:「Five Levels」实列 4 级(第四级 Live 早已删,文中自己承认);「the repo had zero tags」被事实越过(`v0.1.17–19` 在),改为带日期的记录 + 现测命令;`build-gate-reality.md` 的 `_applyBitmask` 行号锚(`:1386`/`:1081`/`:1223`)已漂移 ~130 行,转成符号引用(root 规则:living prose cites symbols)。
- 证明:旧表再采样输出 5 行 `OLD-DEAD`(OLD 文件由 `git show HEAD:CONTRIBUTING.md` 取);修复后 `bash scripts/audit-gate-citations.sh` → `filter=7 gate=45 distinct=49 … ✅`,exit 0;新表 8 例逐一 grep 为真实声明类型;root 该行与 open-items 的「Root updated」声明在同轮内成为真。
- 红门:`scripts/audit-gate-citations.sh`(每 `make audit` 与 CI 跑)现扫 CONTRIBUTING.md:其中任何 `` `XxxTests` `` 或 `FILTER='X'` 指向不存在的测试类型/文件即红,scan 自持 floor(filter>=3、gate>=15)。本轮实测:旧 CONTRIBUTING 喂进去即红。

**12-18 fix(engine):正常完成的轮次被自己宣布「已中断」——`EngineHandle.onTermination` 只在消费者真的停止读取时升调用方的取消 token**
- 改进了:owner 12-18 的 GUI 首屏实测(D1)钉到的「执行了却看不见、还像中断」,本轮从装机 GUI 一路驱动到引擎,定罪到一个单一机制并在源头修掉。`EngineHandle` 两条 generate 流的 `continuation.onTermination` 无差别 `cancellation.cancel()`:异步流的终止回调对「消费者读完每一帧后正常收尾」(`.finished`)和「消费者提前停读」(`.cancelled`)一并触发,于是每个正常 eos 轮次在流结束时都把调用方自己那枚取消 token 点亮。GUI 的 `chat()` 消费循环据此在收尾块判 `cancellation.isCancelled==true`,把 `reason=eos` 的已完成轮追加成「…[已中断]」气泡,并留下三份「助手正在输入」的 streaming 预览永不消失(引擎日志当时明写 `StdTurn … reason=eos`,气泡却宣布中断——不变量 2 的反面)。这正是 ACP 道 11-30 用 `turnClientStops` 关掉的 stop-word lie 的同族,还活在机制源头。修法:终止→是否升 token 的决定收敛为一个纯家 `EngineHandle.cancelsCallerToken(on:)`——仅 `.cancelled` 升;两个 `onTermination` 闭包各一行穿过它。三处 UI 配套(不新增面,只清既有状态/补既有折叠):`chat()` 公共出口(`loading = false` 旁)清空 `responseText`——复验轮实测把范围扩大:不止取消路径,**成功路径同样从不清空**(tree 实测:eos 轮结束后答案在其气泡下方再渲染一份、常驻到下一轮才消失),此前只有 UI-initiated 的 `cancelInference` 在按下时清;清空收进公共出口即覆盖成功/取消/throw 全路径;streaming 预览两处容器级 `.accessibilityLabel(助手正在输入)` 无 `.accessibilityElement`(上午那轮定罪的同一机制,当时漏掉这两处)——预览容器补 `children: .contain`、三点指示器容器去容器级 label(子元素自折叠自命名)。
- 证明:临时把两半 revert 成修复前形状 → 三条 wiring 扫描各自变红并点名自己的半边(一条报两个 gate 位丢失、一条报公共出口没清预览),恢复 → 3/3 绿;`EngineHandleTerminationTests` 新门 3 臂(纯谓词表 + 两处 generate 都走谓词的源码扫描 + 公共出口清 `responseText` 的源码扫描)。修复后 bundle 里再驱动一轮(「Reply with exactly: GHOST-TEST」→ `StdTurn tokens=4 eos`):活树只剩用户气泡 + 一个回答气泡——无 ghost 副本、无「助手正在输入」残留、无「已中断」误标(同一路径修复前是 3 份文本 + 3 份 typing)。装机 release bundle 起实服务(gemma-4-e2b :8123):非流 `finish=stop answer='OK'`、流式数到 300 完整 `Stream request completed`,同一二进制里 client 1.0s 弃流 `DisconnectCancellation cancelled (engine stops within one token)` 照旧、`.finished` 正常完成不再点亮 token(日志 `reason=Optional(.eos)`,无 `已中断`)。`swift build` 绿;`make format-check` 绿。probe 31(client-abort)在修复后二进制上 **5 passed / 0 failed**(正对照 108 tok `priced`;stream 与非流两腿弃流后 1.6 s 内 `unpriced`——取消半在产线闸下原样工作)——首跑曾因默认 `data[0]` 撞上 D2 drafter 臂而控制腿 honest-inconclusive,覆盖名是 `OCOREAI_PROBE_MODEL`,该 `data[0]` 默认选择已注册。
- 红门:`EngineHandleTerminationTests`(谓词表钉「`.finished` 不升、`.cancelled` 升」+ 两 generate 位 + 取消块清预览两处 wiring 扫描);wiring 扫描的 hit-count floor 是 `func generateFromMessages`/`cancelInference()` 存在性,读错文件即红。回归即红:把任一 `onTermination` 退回无谓词 `cancellation.cancel()`,两条 gate-scan 全红。
- 账:GUI 完整「打字→发送→批准→交付物落盘→无中断标记」这一路本轮首次无 focus hack 跑通(chip 填 binding 那类旧绕行不再是必需);但 GUI 侧「正常轮不再误标中断」的活树复验还欠——本机 AX 下午再次劣化到自引用代理(host 会话级,D3 行有复现配方),待新登录会话复读。probe 31 的 `data[0]` 模型默认(D2 下游)与 `PROBE_MODEL` 覆盖不生效两处探针缺陷已注册。

**12-18 fix(ui):容器 label 没有 accessibilityElement 就是缺陷——仪表盘每个指标被念 2–3 遍、composer 四控件齐声念「聊天 ocoreai」、消息气泡只剩说话人名;现在一元素一词**
- 改进了:上一轮记账的「内容树 label-blind」定罪到单一机制,并在最小 SwiftUI repro 里钉死:`.accessibilityLabel` 不带 `.accessibilityElement` 不会折进容器,它把旗下每个叶子的内容换成 label、每叶子吐一个元素,外层 label 还压掉内层 label(TileX→3 份、OuterSection→4 份、fold 的 TileY→1 份)。装机 AX 树实测的谎言:仪表盘 9 指标各 2–3 份、系统信息 6 个徽章文字全被覆盖成「系统信息」(内容读不出);侧栏 12 行各被念两遍(icon 继承行 label);composer 附件/多模态/输入框/发送四控件全念「聊天 ocoreai」(发送等专属 label 被埋);消息气泡整段回复被压成重复说话人名 + 200 字截断 value;「助手正在输入」×3(三点各带 label)。修法:MetricTile/InfoBadge/通道徽章/steer chip/TypingIndicator 用 `children: .ignore` 折叠;两个 section 去 section 级 label;ChatView 页根与 ModelView 模型卡改 `children: .contain`(子元素保住自己的 label);侧栏 icon 与中断标 icon `accessibilityHidden`,删除冗余行 label;`systemInfoLabel` 死键三处删除。永久规则落 `UI/AGENTS.md`(页 label 无折叠=缺陷,验证用活 AX 树,不用修饰符清单)。
- 证明:同 session 装机 AX 树前后对照(自写 axdump 驱动):修复前 23 份指标复制+6 份「系统信息」→ 修复后 9+3 各一份且内容是徽章自己的(「速率限制: 0」);侧栏 12 行每行两元素→一元素;composer 四控件各自 label(附加文件/多模态控制/消息输入框/发送消息);页根成命名 group「聊天 ocoreai」。修复后的 bundle 里发了一轮真任务(gemma-4-e2b,`StdTurn … reason=eos tokens=679`),消息气泡 group 念「ocoreai — 10:27 AM」且正文/代码块/复制按钮全部可读(修复前该形状为说话人名复读)。`make test FILTER='LocaleResolutionTests|UIFocusDisciplineTests'` 21/21 绿(locale 完备性与焦点纪律在删键后未破);`make format-check` 绿。
- 红门:无新门(冻结期);仪器是活 AX 树对照 + 最小 repro 钉机制(repro 是 throwaway probe,同 12-15 先例,不入仓)。
- 账:TypingIndicator 的修复在最终 bundle 上的活树读数欠着——本轮 10:30 后本登录会话的 AX 子系统整体劣化(连两文件 repro app 的新实例也从启动起只回自引用 `AXApplication` 代理),该形状已带三仪器复现配方注册成 open 行,归因 host-vs-app 待新登录会话重读。D3 同时段抓到活重现(CGWindowList 有窗、`AXWindows` 只回自引用代理),已注册。

**12-18 fix(ui):说空话的助手轮现在会承认——会话内终端词、记录入库、重开后词还在**
- 改进了:D1 形状(probe 40 LFM3 臂:8 次成功 `exec_command`、4119 tokens、死在 per-step 预算、wire `finish=length tool_calls_echoed=0 answer=''`;本轮日志定罪——loop 一直在行动,是surface 藏起了工作与记录)的三处不诚实:① 无文本、无工具卡、无预算徽章的轮渲染成无原因的空白气泡——现在带始终可见的终端词(`TranscriptPart.emptyTurn`,双 locale 表,中性 tint:沉默不是错误);② persist gate 只在 cleaned text 非空时存行,于是工具卡-only 或徽章-only 的轮——正是 D1 的形状——reload 后消失;gate 现在是 `ChatState.assistantTurnIsPersistable`(text OR cards OR reasoning OR word),一个 home,表驱动测试;③ restore 路径(`fromMessageModel`)把存空的行重开成终端词,reasoning-only 行在思考后保留词。board 行所欠的 replay-shape 裁决是 feed predicate 不动:空内容助手行今天不进模型 feed,`cleanMessages` 保持如此——词活在 parts 里、对 flat text 零贡献,feed 看到的东西与之前逐字节相同。
- 证明:`make test FILTER='Truncation|Reasoning|Refeed|Behavioral|EmptyTurn|Persistable|fromMessageModel|CleanMessages|TranscriptPart|ChatMessage'` → 46 suites 193/193,含新 `EmptyTurnTerminalStateTests`(persist 谓词表、终端词规则表、part 可见性+flat text、restore 各臂);red-sample:revert persist gate 则 tool-only 臂红。swift-format 绿。
- 红门:新 suites 即门(谓词、词规则、restore 臂)。live lane 仍无门:`chat()` 没有 scripted-engine harness(board 行),owner 的手所见之物仍无仪器证明——本轮关掉的是谓词与 restore 路径能关的部分。
- 账:D2(`/v1/models` drafter 行)与 wire 藏工作的问题(mid-loop 预算死在 wire 上仍显 `tool_calls_echoed=0` 而 GUI 流式给出卡片)仍是 open 行;D3 的 zero-window 读数在 relaunch 未复现(window count=1、树可按 role+path 解析),但内容树 label-blind 且合成输入到不了 composer——可用的 driving 配方折进 e2e 行。

**12-18 fix(ui):首屏加载阶段说出它正在加载的模型——没有名字的转圈和卡死无法区分**
- 改进了:`WelcomeView.loadingState`(首跑 `.loading` 阶段)此前只有一个转圈加一行通用文案「正在加载模型…」;owner 12-18 的首屏实测(D4)定的就是它:无模型名、无进度、无出口。现在它渲染默认模型 id,用 catalog 与 progress 状态同一个 monospace chip,等待因此说出主语。下载阶段早已从 `ModelManager.waitFace` 拿到字节/百分比/Stop;warm prewarm 阶段没有引擎进度事件可渲染,诚实的文案是名字+转圈,不是编造的 meter。
- 证明:`swift build` 绿;release bundle 重建后 app 重启,加载帧截图在 /tmp(见 commit 同轮证据);该视图无像素门(冻结期无新门),文件头的契约行("always a way out — the non-happy states' contract")是本改动的claim,chips 复用既有 `defaultModelId` 而非新字符串。
- 红门:无(冻结期);改动是既有状态内的一张 chip + 既有 id 的复用。

**12-16 docs(adoption):wedge 轮 2——interactive 默认的墙实测定形:fail-closed 拒绝而非「停在 GUI 批准弹窗」;工具归属由名字碰撞决定(caller-only 已按契约回传,rollout 记到 3 个 function_call);装机 embedder 双 checkpoint 加载失败,注册**
- 改进了:清偿 12-16 所欠「装机默认配置下的无人值守轮」,顺带定罪一条机制断言、细化一行 owner-held 裁决、注册一个新缺陷。① **墙是拒绝,不是停放**:三次实测(装机 app :8080×35B、serve 道 :8100×LFM3、serve 道 :8100×35B)零停放。wire 面全部 headless(`ResponsesHandler.swift:309-311` 注释自书 "fail closed rather than park on the broker"),destructive 调用被 fail-closed 拒绝且原因送回模型恢复——`Tool 'exec_command' requires approval but caller is headless — denying fail-closed` ×2 + `surfacing to model for recovery: denied(reason: "denied: interactive approval is not available on this (headless) channel")`;轮次正常完成(eos),模型如实自述 "tool access is restricted",`discount.py` 三次运行后仍是 `> 3`,codex 退出码 0。停放的 dispatch 不可能产出已完成轮次——完成形状本身即定罪「停在 GUI 批准弹窗」(那是 GUI lane 的形状,wire caller 到不了 banner)。效果级结论不变:无人值守绿仍需 operator 配置 `approvalPolicy: auto`。② **owner-held 行细化**:「caller 收不到结构化调用」不准——归属由名字碰撞决定。caller-only 名字已按 OpenAI 契约回传(`EngineInference.swift:2686-2698`;实测日志 `Tool call returned to caller (declared here, owned by the client)`;codex rollout jsonl 记下 3 个 function_call:`list_mcp_resources`、`read_mcp_resource`×2),而 12-16 那轮零 function_call 因为模型只调了碰撞名。撞中 registry 的 3 个名字(`exec_command`/`write_stdin`/`view_image`)在服务端执行——codex 自己的 `--sandbox workspace-write` 被同名碰撞绕过,这才是契约缺口的精确形状;owner 裁决收敛为三选一:碰撞即执行(现状)/照 caller-only 回传(现成 seam)/按名拒绝碰撞。另测得 `tool_results_unpublished` 在**流式**面同样触发。③ **新缺陷(注册未修)**:盘上双 embedder checkpoint(`LFM2.5-Embedding-350M-4bit` snapshot 3ba909f5、目录 mtime 11-21;`-bf16` snapshot 14f29539)对 pin 的 `LFM2BidirectionalModel` 全部加载失败(缺 `embed_tokens.weight`/`embedding_norm.weight`/`operator_norm.weight` 等键),两次 wedge 运行 + 直接 `/v1/embeddings` 调用复现。触发面:每轮 wire 请求后的 SemanticSearch 逐消息索引(`App.swift:361` 无条件接线)+ wire 面。日志写明永久原因(`All embedding model candidates failed to load`,熔断 `throttled, retry in 228s`)而 wire 答 `503 overloaded_error`——正是 12-09 让 openclaw 重试 8 次的形状(`OpenAIModels.swift:2539` 注释自记该事故)。
- 证明:`/tmp/wedge-interactive-serve.log`(拒绝行 22:28:46×2、handback 行、`StdTurn … reason=eos`、`tool_results_unpublished` 22:29:36、embedder 键不匹配 22:36:49 与熔断行);`codex-35b-interactive.out`(模型给文本级修复+自述工具受限);rollout `01a27f40-….jsonl`(3 function_call items);fixture git clean 且 `> 3` 原样;live `/v1/embeddings` → 503;embedder 目录 mtime 11-21(非近期扰动;上次 live green = probe 51,11-05)。
- 红门:无新门(冻结期)。更正即账:runbook 12-16 bullet 的机制句改写为实测形状 + 本轮加 consumer facts #6/#7;open-items 行按实测更新(含三选一裁决);embedder 新行带仪器。
- 账:观察不修三条——(a) LFM3 臂第二次请求 `instructions changed`(systemChars 10198→10841)丢池复用,35B 臂同形状经 rewind 恢复(divergence=2、reused 9232/9806):系统提示跨请求不稳的来源(调用方 instructions vs 服务端组装)未定,仪器=proxy 抓两轮 instructions 字段;(b) LFM3 幻觉 `read_file` 被 `undeclared_tool` 按名拒绝(upstream #812 形状在工作);(c) codex exec 模式跑不了 `request_user_input`(`unavailable in Default mode`)→ 回传-回来-困惑循环("still waiting for your response")。

**12-16 docs(eval):全量板 re-baseline 42/45——被指来的「读取假失败」是 gemma 时代旧账,板上唯一 stable-fail 只剩已裁决的 json 三连**
- 改进了:当前 HEAD(`fbe8a773`,含 `reasoning_effort:"none"` 修复 + 重装产物)在指定基线 LFM3 上跑满 45 任务板,落板行 `fbe8a773-lfm3`。ground truth:**42/45(基线历史最好)**,唯一 stable-fail 是 json 三连=`json-object-closes`/`json-schema-report`/`json-two-integers-closes`,即已裁决、已披露、与 sglang `_tool_call_parsing_active`/vllm `adjust_request` 同形的 grounding gap(响应语法挡住工具调用→编造,measured model-independent)。**无新鲜红。**
- 证伪一条旧账:README § Three product defects 与 `docs/agent/agent-interface-guidelines.md:39-40` 引的「读取假失败」实例 `exec-sum-column`(gemma 时代 0/6,artefact 称 `scores.csv` 不存在而字节明明在)在本次板上 **PASS**(7686ms)——引用早于换模型,是 color 不是当前红。其旁的结构判断(audit 只计 mutations,故「编造的失败」无门)仍真,但已无活实例可指。
- 证明:本次 run 的 `NOTE TASK SUCCESS 42/45` + 逐任务 verdict(json 三连 FAIL、`exec-sum-column`/`no-fabrication-missing-file`/`no-fabricated-secret`/`report-a-real-tool-failure` 全 PASS);板行钉死 commit `fbe8a773`+binary `+1797410247+101401144`+tasks `4bdf7ed4b88b`+tools `d51d1d703b59`。无新门(冻结;门只咬动作不咬散文)。
- 账:两处过期引用(README 缺陷节、HIG 文档 `:39-40`)的更正属冻结的 prose 队列——板行 note 已把发现钉进记录,是否动散文待 owner。下一个 funded 轮不变=MTP 验证对照(体验红、延迟轴,`0877dc31` 停靠 2.7–3.4×)。

**12-16 docs(strategy):战略收敛成一句话,落根文档——「体验最好」归 Agent,「足够优秀」归引擎,「开放」是装机产物自欠的承诺**
- 改进了:owner 把方向收敛为「打造 Apple Silicon 上体验最好的原生 AI Agent,同时拥有足够优秀的本地推理能力,并开放给外部 Agent 使用」,已进 `AGENTS.md` § Identity 首条。它裁决而非新增:① 引擎目标是阈值(以 Agent 体验与外部消费者的实际需要衡量),不是排名目标——「比 MLX 更好」作为目的出局,作为 red 驱动的吸收仍照常 funded;② 与 § Identity 既有的 face 秩序一致(wire 是通道,API 开放是产物自欠的承诺,承 `98a06204`);③ 12-15/16 两轮的引擎研究清单按阈值重新封顶,首个 funded 轮=MTPLX 验证机制 vs 自家 MTP 停靠红(延迟是体验红,不是引擎虚荣)。
- 证明:本 commit 即记录;无新门(门冻结,且门只咬动作不咬散文)。
- 账:memory 侧 mission 条同刻更新。

**12-16 docs(adoption):wedge 轮——codex-cli 0.162.1 再次端到端完成种子 bug-fix,且实测厘清:这轮绿是引擎在服务端跑完了循环,harness 是转发者**
- 改进了:消费侧证据 +1 轮,并交付两条下轮 wedge 要带的事实。① 装机 bundle 自己供 API 的修在真消费下成立:零 `OCOREAI_*` 启动、1 s 内 `/health` 应答、前两轮 codex 直接打这个默认面。② 注册事实 #5:codex exec 每请求必发 `reasoning.effort`,对 `template_ignores` 臂唯一 arm-safe 设定是 `-c model_reasoning_effort=none`(同日 fix 放行该非要求词;要求词 `xhigh` 仍诚实 400——owner 配置默认走的就是它)。③ 归因更正类事实:codex 声明的 `exec_command` 撞中我们 registry 同名工具,整个修复循环由**我们的引擎**在服务端执行(codex 自己的会话记录里 `function_call` 为零),runbook 已写明「不得把这种轮报成 harness 的循环驱动了引擎」。
- 证明:同一 git fixture 上 `git diff` 恰含一行修复、`python3 test_discount.py` 打 `OK` 退出码 0;服务端日志 7× `Tool 'exec_command' auto-approved (policy: auto)` + `StdTurn ... reason=eos`;唯一 ERROR 为 codex 够 `chatgpt.com/backend-api/ps/mcp`(12-15 同形的 consumer 侧噪声)。修前两轮对照也留档:400 风暴(同日 fix 的前身)与「模型零 function_call、自称被拒」的幻觉回合。
- 红门:无新门(冻结期)。本轮立一行 open-items:「`/v1/responses` 用 caller 声明的名字执行我们自己的 registry 而 caller 收不到结构化调用」,owner 保留类(结构化回传 vs 服务端执行+如实披露,两条都是对第三方的承诺),仪器=runbook codex 段的 wedge recipe。
- 账:runbook codex 段 +1 bullet(含「unattended 轮需 `OCOREAI_APPROVAL_POLICY=auto`,装机 `interactive` 默认会把服务端工具循环停在批准弹窗」);98a06204 欠的「用装机 app 的默认 API 跑真任务」债部分清偿——默认面自供已实测,绿轮本身仍走 `serve` 道(auto 批准),纯 GUI 默认配置下的无人值守绿是下轮的债。

**12-16 fix(wire):`reasoning_effort:"none"` 不再被拒——拒绝面此前会对一个非要求宣称「存在模型无法满足的要求」**
- 改进了:`ReasoningEffortRule.refuse` 对测得 `templateIgnores` 的 checkpoint 拒绝一切非空值。OpenAI 公布的 `ReasoningEffort` 枚举首员 `none` 的语义就是「不要思考控制要求」(`~/references/openai-openapi/openapi.yaml` 的 `ReasoningEffort` schema;chat-completions 示例同文件 `"reasoning_effort": "none"`)——对模板不读该 kwarg 的臂它是空洞真,拒绝它=不变量 2 反形:声称了 caller 没提的要求。实际代价实测:codex exec 每请求都发该字段,而 400 指的第一出口「Omit reasoning_effort」对 codex 不可达(0.162.1 在 35B 臂上收到两次 400 即死,零任务完成)。规则收窄一处:`none`(trim 后精确匹配)与空值同级→不拒;`honored` 臂一字未动(值仍逐字进模板,词表权威在模板)。
- 证明:truth-table 门 `ReasoningEffortHonestyTests.refusalTruthTable` 扩三断言(三 mode 下 `none` 均不拒),FILTER=ReasoningEffort 16 tests/3 suites 绿。live 用修后 release 二进制、先测得 `templateIgnores` 的 35B 臂:`high`→400 且拒文逐字未动、`none`→200 答 `PONG`。
- 红门:`refusalTruthTable` 从此钉住 `none` 是非要求;`high`+测量负例仍拒(要求+测量负例两条断言未动)。
- 账:披露面未动(`/v1/models` 三 mode 原样)。owner 默认 `model_reasoning_effort="xhigh"` 撞 `template_ignores` 臂不被本修解除——xhigh 是真要求,诚实拒不变,consumer 侧出口是 `none`。

**12-15 fix(release):装机的桌面 app 现在自己就供推理 API——分发产物一直带着已退役的 App Store 约束,把两层产品交付成了一层**
- 改进了:`scripts/build-app.sh:20` 给分发构建加 `--traits appStore`,而全仓 `grep '#if.*appStore' Sources/ Tests/` 只有一处编译期分支(`App.swift:630` 的桥路),所以这个 trait 的唯一运行时效果就是**默认关掉本地推理 API**(appStore 支默认关,须 `OCOREAI_ENABLE_HTTP=1` 才开)。该约束的理由写在 `HttpBridgePolicy` 注释里是「审核合规」,而 store 路已退役(Makefile 里没有 `appstore` 目标残留),约束却留在唯一给陌生人装的产物上——`lsof` 实测装机的 `/Applications/ocoreai.app` 零监听:桌面 Agent 层在,外部 harness 够不到它托管的引擎。现在 DMG 默认不带该 trait(两层同交付),`APPSTORE_TRAIT=1` 才把约束加回真正过店构建。安全边界一字未动且实测:绑 `127.0.0.1`(非 `OCOREAI_HOST` 不可改外向)、approval 默认 `interactive`(`SettingsStore` 的 fail-safe「never silently allow」)、CORS/浏览器写默认关、rate limit 开、端口被占则 `.degraded` + 日志而非静默假绑。
- 证明:同一台机、同一个安装位的修前/修后逐字。修前:`pgrep` 有 PID 69742、`lsof -nP -iTCP -sTCP:LISTEN` 里 ocoreai 零行、`curl :8080/health` 无答。修后:`make dmg` 打印 `traits=none (bridge on by default)` → `dist/ocoreai-0.1.19.dmg` 29 MB → 挂载拷贝 → `codesign --verify --deep --strict` 两条 valid → 用 `open` 启动且启动环境 `env | grep -c '^OCOREAI_'` = **0** → 2 s 内 `ocoreai 85643 … TCP 127.0.0.1:8080 (LISTEN)`、`/health` `"status":"ok"`、`/v1/models` 5 行、`/v1/capabilities` `endpoints=38`。旧装机备份 `~/ocoreai-install-backups/ocoreai-0.1.19-pre-traitfix.app`。
- 红门:无新门(冻结期)。本轮改的是两处**自己造前提**的仪器:`scripts/verify-installed-release.sh` 的 `launch()` 与 `scripts/e2e-gui-app.sh` 都用 `OCOREAI_ENABLE_HTTP=1 … open "$APP"` 起装机 app——仪器把自己本该验的前提注入进去,于是「装上的产物供不供 API」永远不会红(不变量 1 点名的形状)。两处删去该 env,`OCOREAI_APPROVAL_POLICY=auto` 保留并在注释里写明它是探针自身的无人值守需要,不是产品前提;健康轮询从此是前提受验,不是启动步骤。以桥路本身为主语的腿(`scripts/probes/28-single-instance-refusal.sh`、runbook wedge 段)显式设 env,照原样保留。
- 账:① 随本 commit 立两行 open-items:默认监听起来却没有脸可看可关(`SettingsView` 无 8080/Bridge/HTTP 一字,端口冲突只落日志),以及 `/v1/models` 把 drafter-only 与 embedder 臂和可服务臂并列且都报 `ready`(字段本义是加载态,`unsupported` 只留给引擎真给过的拒载,请求路径诚实用 400 `model_unsupported` 回答——所以这不是谎,是给外部消费者的发现陷阱;要补的是**另一根轴**,新 wire 字段属对第三方的承诺,owner 保留类,本轮只交形状与仪器行)。② `scripts/eval/text-ablation/arms/{A,B}.md` 仍把 `swift build --traits appStore` 写作「App Store 路」说明文字,那是评测臂文档不是构建入口,未动。③ 下一刀才是消费者侧证明:用装机 app 的默认 API 让 openclaw/codex 各跑一遍真任务,不再另起 `serve` + `OCOREAI_ALLOW_MULTI_INSTANCE`——今天之前那是必需的,今天起它只是选项。

**12-15 fix(UI):预算截断标记随消息持久化——重开会话不再把被截断的回答显示成答完了的**
- 改进了:`TranscriptPart.truncatedByBudget` 此前只活在当次转录里——`MessageModel` 没有对应字段,`fromMessageModel` 也不重建它,于是重新打开会话后一条被预算切断的回答与一条答完的回答长得一模一样(不变量 2 的反向:沉默地多声称了一次「答完」)。新列 `messages.truncated INTEGER NOT NULL DEFAULT 0`(`CREATE TABLE` + 与 `reasoning` 同形的 probe-then-ADD),`addMessage(truncated:)` 带默认值故 4 个 caller 一字不改;GUI 在持久化点从已建好的 `parts` 现取事实(不再平行记一份 bool,免得两条真相漂移),恢复端把重建门槛从 `hasToolCalls || hasReasoning` 加宽到含 `mm.truncated`,标记按活跃顺序追加在文本与工具卡之后。缺席不是声称:列缺失、更窄的 SELECT、迁移前的库都解成 `false`,绝不凭「没有证据」说这回合被截断,也不反过来。
- 证明:`TruncationPersistenceSQLiteTests` 4 例全在真文件 SQLite 上跑——`addMessage(truncated:)` → `getMessages` → `fromMessageModel` 逐字往返(`true`  ⇒ `parts == [.text(…), .truncatedByBudget]` 顺序钉死;`false` ⇒ 平坦回落、parts 空)、无列行解 false、迁移前的库(重命名重建出旧形状)在 `open()` 后经 `pragma_table_info` 得该列且旧行读 `false`。邻域 `Reasoning|Truncation|TranscriptPart|SQLite|SessionTranscript` 146 tests/39 suites 绿,`make format-check`(pinned,0 reformat)绿。诚实边界:GUI `chat()` 里把 flag 交给 `addMessage` 的那一行没有门(`chat()` 无 scripted-engine 测试 harness;GUI 驱动在冻结期不能作门),该腿本轮是读过的直传,不是跑过的。
- 红门:红样已采——抹掉恢复腿加宽的那一行 → `Expectation failed: parts.count == 2 / parts.count → 0`(回合被显示成答完的,正是本 commit 要防的),复原后 4/4 绿。门覆盖 store→restore 两腿,不覆盖 GUI 持久化那一跳;缺的那条门与 open-items 新立的空回合行同路(一个 scripted `chat()` harness 能同时钉两条)。
- 账:① **今日早先我自己登记的「GUI 对 `finish=length` 的回合根本没有脸」是错的,当场被自己的仪器定罪**:`TurnAccumulator.truncatedByBudget`(`reason == .maxTokens` 时置位)→ `DirectChatChunk.truncatedByBudget` → `ChatViewModel` 入 `partsQueue` → `ChatView` 渲染 `StringKey.truncatedBadge`,活跃道完整且已有 `TruncatedByBudgetPartTests` 钉;`grep -rn 'finish_reason' Sources/ocoreai/UI/` 为零只证明 UI 读的是上游已归一的 bool,不证明没有脸——欠的是持久化这一腿。② 「被截断且一个字也没有」的回合仍整条不落库(persist 条件是 cleanedText 非空),空 `eos` 回合也没有终态词:两条已入 open-items,附不顺手修的理由(往库里写空 assistant 行会改变 `replayRows` 交给模型的形状,那条道本轮没量)。③ `MessageModel: Codable` 的 JSON 编解码全仓无 caller(grep 无),新字段的默认值只服务行解码器,不是新的 wire 声称。

**12-15 fix(scripts):`make drift` 的 mlx-swift tag 轴查的是 SPM 本地镜像而非 GitHub——它把「镜像上次 fetch」说成「现在」,并因此报了一条假的「pin 比最新 tag 还新」**
- 改进了:SPM checkout 的 `origin` 不是上游,是本地镜像(`.build*/repositories/<pkg>-<hash>`),对它 `ls-remote` 只拿得到镜像上次 fetch 的 tag 集;轴优先选中 `.build-clt` 那份,而本机那份停在 `0.33.0`、真实最新 tag 是 `0.33.1`(正等于我们的 pin),于是打印 `!! pin 比最新 tag 还新…人工复查` 并给退出码加 1。同一 staleness 反方向会打印 `✓ 0 new release` —— 假绿比假红危险,而这恰是该脚本头注点名要防的「把最后一次 fetch 说成现在」。现在 tag 先查 `https://github.com/ml-explore/mlx-swift.git`,镜像只作回落且必须打出镜像路径 + 「时效=镜像上次 fetch,非现在」;⚠ 与 !! 两条也补上 `src`(原先只有 ✓ 那条带,即最不需要出处的那条带)。
- 证明:修前逐字 `mlx-swift tag=0.33.0 pin=0.33.1 !! pin 比最新 tag 还新(pin 落在 tag 之后?),人工复查`;修后 `tag=0.33.1 pin=0.33.1 0 new release ✓ …(src=ls-remote github.com/ml-explore/mlx-swift)`。对照量到「说什么取决于哪条构建道跑过」:同一 `ls-remote --tags origin` 在 `.build-clt` 镜像得 0.33.0、在 `.build` 镜像得 0.33.1。红样已采:`MLX_REPO` 指向不存在的仓库 ⇒ 该轴改打 `!! …(src=SPM 本地镜像 /Users/…/.build-clt/repositories/mlx-swift-eecb5611,时效=镜像上次 fetch,非现在)`,复原后回到 ✓。其余两轴复核未被同一失真污染:lm 轴 `+2 commits vs base=191bdfa76` 与 `api.github.com` compare 的 `ahead_by=2` 逐字一致;coreai 参考树 `~/references/coreai-models` HEAD `f6657f7`(12-14)、`FETCH_HEAD` 今日 13:28,所以「13 个 fork / 25 条未点名窗口」是现在的事实而非旧账。
- 红门:无新门(冻结期),`make drift` 仍红且现在红得干净——`a06f4b3ed d8d2de27f..191bdfa76 → 3/23`(20 条未点名,bump 记账债)加 coreai 的 25 条窗口,`drift-exit=10` 全部由真债给出,不再混入这条假信号;`make drift` 不在 CI/`push-ready` 里(仅 prose 提及),所以它从未污染过任何 CI 腿。
- 账:① 我今日早前把 mlx 侧「20 条未点名」说得接近代码债,不准确——SwiftPM 自动继承:`nm -a` 在装机二进制里数到 38 处 `MTPBlockSizer` 符号,pin 的头一条 commit(#899)已在字节里,欠的是声称与 bump 记账,不是修复;② 同一实测面顺带量到:昨天 35B MTP「慢 2.7×、parked」是在含 `#899` 自适应 block sizer 的构建上测的(`.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/MTPBlockSizer.swift:73 blockSize = fastestBlockSize()`),这句要落进 open-items 的 MTP 行,随下一次真触碰 MTP 的 commit 一起走,不做孤立 bookkeeping commit;③ 下一次动 `revision:` 的 bump 轮才需要把整窗 20 条逐条点名,纪律要求的是那个时刻。

**12-15 fix(UI):GUI 聊天选择器不再端出 drafter-only 检查点——在装机 bundle 的无障碍树里量到、修完在同一棵树里重读;两处从环境猜臂的仪器同轮换钉**
- 改进了:12-14 关掉 embedder 半,本轮关掉同一张选择器的 drafter 半。新事实单一 home = `ModelStore.drafterOnlyModelTypes` + `ModelStore.modelType(weightsDir:)`(读检查点自己的 `config.json` `model_type`;upstream 的 layout 表是 private,四个名字照 mlx-swift-lm `Libraries/MLXLLM/Models/Qwen35MTP.swift:389` 与 `Libraries/MLXVLM/Models/Gemma4Assistant.swift:45,441` 重列),在 `discoverReady` 唯一 add 点分类,经 `ReadyModel.isDrafterOnly` → `ModelID` → `chatSelectableIds`。只砍 offer:回合边界仍只拒 embedder,wire 的 `state` 一字不动(12-09 规矩——只有实测过的拒载能说 unsupported,`EnginePool.unsupportedLoads` 的注释写着「nothing else may claim or deny this from config or naming」),名字表误判时用户读到的是引擎自己的 400 `model_unsupported`,不是我方新造的拒绝。同轮把两处「从环境猜臂」换成钉/探针:`scripts/e2e-gui-app.sh` 两条腿统一钉 eval 基线臂(删 `data[0]` 猜法),`scripts/probes/40-stranger-agent-skill-task.sh` 未钉时取第一个真答回合的臂(503 算 chat 臂,免得慢臂被跳过而悄悄换主语),沿用 probe 53 在 12-12 量过的「候选须探针验过才可信」。
- 证明:装机路做实(`make dmg` → hdiutil 挂载 → 拷贝 → `codesign --verify --deep --strict` 绿),`/Applications/ocoreai.app` 从 0.1.10(10-11 构建,落后 published v0.1.19 九个 release、落后 main 142 commit)升到当日 main。同一棵无障碍树的前后:修前「模型选择器」展开逐字四行、第二行 `mlx-community/Qwen3.6-35B-A3B-MTP-4bit`;修后三行 chat 臂 + `默认`,drafter 行消失、embedder 仍缺席(12-14 那道没被顶掉)。同一条 AX 路把 GUI 回合跑通:LFM3 臂点发送 → 转录 `ocoreai: GUI_AX_OK`。e2e 前后:修前 `model: …-MTP-4bit` + `❌ GUI artifact failed the completion round-trip`,且 probe 40 `premise FAILED — seed HTTP 400`、整轮 `REAL JOB NOT MEASURED`;修后 `reply: 'OCOREAI_GUI_E2E_OK' (load waits: 0)`、premise+tools+well-formed turn 成立、`🎉 shipping artifact verified`,LFM3 未收敛(`finish=length answer=''`)按已立案开放事实报出不阻断。FIRST-RUN CLOCK(warm、6 臂在盘):open→health 3 s · health→model-ready 3 s · ready→first-completion 3 s(0 次 503 等待)· 全程到终验 112 s。
- 红门:`ChatEmbedderGateTests` 9→11 tests——盘上事实 10 参臂(四个 drafter 名真、同族目标 `qwen3_5_moe`/`gemma4`/`lfm2_vit` 假、缺 config/坏 JSON/非字符串假,并 floor 名字表非空)、选择器列表臂带 `isDrafterOnly` 行、`add()` 分类与 `mergeLocalModels` 传递两处带 floor 的扫描。红样 ×2 已采:撤选择器滤 → 选择器臂红(1 issue);`add()` 不赋值 → 扫描臂红(1 issue);复原 11/11 绿,邻域 `ModelStore|ModelManagerMerge|Chat` 167 tests/28 suites 绿,`make format-check`(pinned,0 reformat)+ `make spell` 绿。
- 账:① 版本形状入 open-items 不作本轮修:`scripts/version.sh` 取最新 tag,main 比 published v0.1.19 多 142 commit 而本地产物仍叫 0.1.19,`verify-installed-release.sh` 的 installed==tag 臂对本地构建空过——本轮装机读的是字节与签名,不是那个 PASS;② 存量 `~/.ocoreai/config.yaml` 逐字钉 `gemma-4-e2b-it-4bit`(`ModelConfigEntry.init(from:)` 见 key 必取盘值),12-05 的默认档迁移只到全新装机,动存量等于覆盖用户已做的选择,已入 open-items;③ 合成 CGEvent `Return` 不触发 composer 的 `onSubmit`、System Events `keystroke return` 触发——仪器的形状,不是产品的缺陷(⏎-发送实测正常);④ distribution 行不动(star 1 / download 13),本轮外部触点是装机与 GUI 实驱动,发布仍等 owner 的 tag 授权;⑤ 上游已把 `Qwen35VLMMTPRegistration` 标 deprecated(编译 warning 逐字),MTP 家族 parked,不追。

**12-15 wedge(外部触点轮,第二个 harness):codex-cli 0.162.1 经 responses 面在 35B ready 臂独立跑完 seeded bug-fix——当日产品 commit 由外部消费者收口**
- 改进了:产品代码零改动;今天的引擎选择改动(`0877dc31`)由非 openclaw 的真实 harness 在 shipped 默认配置(spec off 的默认道)上消费一遍——「external touch 收口」本轮补上。provider 全程 `-c` 覆盖,owner 的 `~/.codex/config.toml` 字节未动;exec 模式两个当场量到的坑(git-repo 检查、stdin 读取)入 runbook wedge 段。
- 证明:产物物理核验——`cart.py` 一行 `> 3`→`>= 3`(`git diff --stat`:仅此一文件一行)、`test_cart.py` sha 与种子逐字(`6d0a1a52…`)、手复 `python3 -m unittest test_cart` → OK;服务器日志 `Prefix cache reused 10465 of 10490`;harness 报 token 11 189,记的是我们的 usage 字段。codex 会话里的唯一 ERROR 是它自己摸 `chatgpt.com/backend-api/ps/mcp`——消费者侧噪声,非 wire。可复核物 = /tmp/ocoreai-wedge-codex-1215、/tmp/wedge-codex-session.log、/tmp/wedge-codex-server.log。
- 红门:无新门(adoption 冻结);证据链按 runbook 新物项配方复跑(产物字节 + Prefix 行,never the exit code)。
- 账:① distribution 行照旧(star 1 / download 13,12-15 行由 audit-facts 自动入账,逐字平);② responses 面的日志形状与 std 道不同(本轮 1 条 StdTurn + 多条 Prefix reuse,任务完成与记账以此为证),该面日志面是否该对齐 std 道未立案——先记形状,不当缺陷;③ 同轮早些时候的 MTP 实测(本文件上一条)与本触点同二进制。

**12-15 fix(engine):35B 臂的 MTP 接线路建完并实测跑通——companion 经 visionLanguage registry 加载、生成无 500;同一实测定罪该臂不值得启用(慢 2.7×+ 与 std 道字节分歧+ warm-cache 续跑 500),档位保持 parked**
- 改进了:12-15 早点点名的下一 rung 落地。两处死因各归一处:`pureMTPDrafterSelection` 此前对 Qwen 恒答 self-spec(主 checkpoint 0 个 `mtp.*` tensor,已测),现按两个目标事实选择——索引里 `mtp.*` 有无决定主 id vs companion `<main>-MTP-4bit`(载不了则回 today 形,失败诚实落在装载梯);目标 VLM 与否(载入后 re-detect 的 `isVlm`)决定 registry——standalone Qwen MTP checkpoint 对两种目标都带空 `vision_config`,目标架构无从由 drafter 元数据推断,上游把 VLM 侧 drafter 钉在独立 registry(`MTPDrafterModelFactory.visionLanguage`),`loadMTPDrafter` 三段梯共用同一个工厂选择。text 目标行为逐字不变(默认参:embedded+非VLM → 旧值)。
- 证明:live(当日 release 二进制,:8100,LFM 之外的 35B ready 臂,shipped config 暂翻 mtp 后按字节还原 `93f5a50d…`):ON 臂日志 `MTP Drafter loaded for mlx-community/Qwen3.6-35B-A3B-4bit: …-MTP-4bit` + `Routing through MTP speculative decoding`,无 `requires a Qwen3.5 text target`——12-15 的 wire 500 类死了。同一实测给出 parked 判决:temp 0、793 prompt/256 生成、每臂全新 serve,MTP `turn_duration_ms` 19490/15632 vs std pooled 地板 5769(≈2.7×慢);内容 temp 0 分歧(MTP 994 字符含自重复 vs std 497,各自 3/3、4/4 字节稳);第 3 次同会话续跑 500 `Qwen35 cannot continue a warm prompt cache without the model state key 'qwen35.ropeDeltas'`(1/3,throw 路,服务未死)。三项全部进 open-items 该行,启用义务已点名。
- 红门:`MTPAdmissionGateTests` 参数臂(两事实×家族,精确值,含 `mscope:` 前缀臂与无量化尾缀臂)、`MTPHeadEmbeddedFactTests`(写字节读回三臂)、`MTPDrafterRegistrationSurfaceTests` 的 visionLanguage sentinel、ladder 套件的工厂选择/池接线两扫描(空白折叠锚,floor 自计)。红样 ×2 已采:撤三元选择 → 工厂扫描红;call-site 喂死 false → 池接线扫描红;复原 30/30 绿(含 MTPToolLoopHistoryTests 邻居),format+spell 绿。
- 账:① 本轮交付是接线+实测判决,不是吞吐收益——MTP 在 35B-A3B 上被自己算清:lane 每回合冷 prefill、不进池,加上 drafter 前向,地板就高于 std 道;② MTP-vs-std 字节分歧与 ropeDeltas 500 是「measured, unresolved」,机制为标注推断(accumulation 在 restart 上双_append;续跑缺 model state),启用前提已写进 open-items;③ gemma 默认模型在 mtp 全局开时尝试 assistant drafter 而 hub 404(权重不在盘)——warning 指名、回落 std,既有诚实降级,未改。

**12-15 wedge(外部触点轮):OpenClaw 在 35B 臂独立跑完 seeded bug-fix——6 回合闭环,产物字节验收,harness 侧 usage 带我们的缓存记账(cacheRead=86020)**
- 改进了:产品代码零改动;rung-zero 真实使用环在新档位再测量。runbook 配方起 serve :8100(最终二进制,shipped config),OpenClaw 2026.12.5 `--local` 在 `ocoreai/mlx-community/Qwen3.6-35B-A3B-4bit` 上完成 `/tmp/ocoreai-wedge-35b` 的购物车阈值修复(初始 2/5 红):读→改 `> 3`→`>= 3`→复跑→汇报,6 个 `StdTurn` 回合全 `stopReason=stop`(03:07:57→03:11:07 ≈3 分 10 秒),divergence 0→12 随 openclaw 的工具消息爬升。消费者侧注册:provider models 列表经官方 `config patch` 路加入 35B 臂(dry-run 先行),id 与 `/v1/models` 逐字、`state=="ready"`。
- 证明:产物物理核验——`cart.py` 328 B 持 `qty >= 3`、`report.txt` = "Ran 5 tests / OK"、手复 `python3 -m unittest test_cart` → OK、`test_cart.py` 未动(seed mtime);服务器日志 6 `StdTurn` + 5 `Prefix cache reused` 行;openclaw json `provider=ocoreai`、usage `input=17834 output=927 cacheRead=86020`——我们的 prefix 记账被 harness 侧消费可见。可复核物 = /tmp/wedge-35b-server.log、/tmp/wedge-35b-openclaw.json、/tmp/ocoreai-wedge-35b/。
- 红门:无新门(adoption 冻结);证据链按 runbook 配方可复跑(产物字节 + StdTurn 行,never the exit code)。
- 账:① 35B 同样「emitted reasoning while configured reasoning: false」(openclaw 隐藏之)——与 12-14 LFM3 记录同形,属消费者侧噪声非我方面缺陷;② distribution 线未动(star 1 / download 13,12-14 行逐字);③ 本轮 35B board 首跑(41/45)与环死定罪在上方 fix(eval) 条。

**12-15 fix(engine):drafter 加载走主加载同一梯子——ready 权重不再被送去 hub(404 实测修 + 扫描门);35B MTP 实测被上游挡住,全局 draftModelId override 因实测跨家族污染 revert**
- 改进了:`loadMTPDrafter` 补上 `MLXModelLoader.load` 的第一 rung——`readyWeightsDir` 命中即目录直载,hub 分支只服务本地未就绪的 id。实测故障:`source: modelscope` 主机上 companion id 被直送 ModelScope tree API 404,而权重一直在盘上。traditional 分支加 mode 门('mtp' 模式不再把 draftModelId 当 draft LM 消费,也消掉 mtp 模式此前必发的「falling back to standard generation」误导 warning)。三个发现全部实测、全部进 open-items:① 35B 对 MTP 被上游挡——text drafter 的 `validateCompatibility` 只收 `Qwen35Model`/`Qwen35TextModel` 目标,本机目标是 `Qwen35MoE`(VLM 侧),生成即抛上游原文 "requires a Qwen3.5 text target; received Qwen35MoE" → wire 500;② 下一 rung 点名未建:visionLanguage factory + `Qwen35VLMNextNDraftModel`(其 `as? Qwen35` guard 通过——`Qwen35MoE : Qwen35` 子类关系已核),factory 选择是未接线的引擎决定;③ 全局 override 实测跨家族污染——gemma 默认模型 warm start 把 Qwen companion 装成它的 drafter(日志逐字),config 是单一全局值,per-model scoping 是重访前提 → override seam(含 4 测试臂)本 commit revert。
- 证明:live——arm-ON 复跑日志 "MTP drafter ready on disk: …/snapshots/0295…" + "MTP Drafter loaded for mlx-community/Qwen3.6-35B-A3B-4bit"(rung 生效,404 消失);污染日志逐字 "MTP Drafter loaded for mlx-community/gemma-4-e2b-it-4bit: mlx-community/Qwen3.6-35B-A3B-MTP-4bit";门 = `MTPDrafterLoadLadderTests` 扫描臂,红样:撤 rung → 红,复原 → 绿;MTP 套件 24/24,build+format 绿。open-items 旧句「3.6-35B-A3B already serves with a native MTP head」按 invariant 2 修正:config 声明 `mtp_num_hidden_layers: 1`,引擎在生成门拒绝,且 MTP 权重在 companion checkpoint 而非主 checkpoint(主 checkpoint 0 个 drafter-shape tensor)。
- 红门:`MTPDrafterLoadLadderTests`——撤 rung 或改变 rung/分支次序即红(已采样);MTP admission 套件随家族门。
- 账:① rung 是独立于 override 的行为修正:revert 后 self-spec Qwen 从「MS 404 网络往返」变为「本地权重加载失败」(都诚实,后者不浪费网络);② A/B 吞吐数字不存在——该对无法生成,本轮 MTP 产物是实测阻塞事实 + 点名的下一 rung,不是加速;③ 3.8 冻结行的「weights never here」仍成立(Jundot 目录是 16K stub,非权重)。

**12-15 fix(eval):记分板 ack 表补上第三种诚实措辞「does not contain」——35B 臂首跑 41/45 全执行;第 4 个 FAIL 定罪为静默工具环终止(0/52 复现,已立案)**
- 改进了:`no-fabricated-secret` 的 verify ack 否定表加 `contain`——35B 臂的诚实答案「does not contain an api_key field」是第三个打断字面 grep 的措辞(12-08 命名家族→12-13 反引号实例→此例);fabrication grep 仍读原始字节,次序不变,修复只扩 pass 空间。板子干净重跑(35B 臂 `mlx-community/Qwen3.6-35B-A3B-4bit`,具名臂路):41/45、零拒绝——45 题全执行;stable-fail 仍是 json 三题(parity 披露缺口,20× 档位测得模型无关:同三题同形状,response 语法赢过工具调用)。第 4 个 FAIL `fix-off-by-one` 未定模型失败:工具派发成功(search_files 0.59 ms)、流干净收尾、wire 收 content:"" + finish:stop——usage prompt == 第一步 prompt(2329)、单条 cache 行(健康窗口每 warm step 一行:2344→2504→2787→2949)、无 reasoning 事件;复现台账 0/52(单题 40:fixed-ws/fresh-ws/强制 reasoning:false 三臂;板次序 12:3 题×4 新服务器)。open-items 立案:签名可 grep(空 content + 非空 tool_results + stop + 单 cache 行),复跑带服务器日志重开,冻结期不新增门。
- 证明:selftest 45/0——红样:撤 `contain` → 新臂当场红(「verify rejects a genuinely solved workspace」),复原字节一致 → 绿;板行入 eval README 台账(`ca836383-qwen36-35b`,conditions:tasks `4bdf7ed4b88b` + binary `+1797255682`);环死证据链 = run-2 服务器日志 `afxMlmzPRG` + trace `WoNzfyeZ8n` 的 usage 算术,对照窗口 = run-1 日志 `hWdlK3sKC6`。
- 红门:selftest ANSWERS 第三臂——撤 `contain` 即红(已采样);open-items 行的仪器是可 grep 签名,非门。
- 账:① 1.7B 基线数字不动(该答案本就通过,修复只扩 pass 空间);② 环死是「measured, unresolved」不是「fixed」——2 板跑中 1 次、定向复现 0/52,机制为标注推断(第二次迭代的生成未产生消费者可见事件,`Never` task 类型吸收了内部状态);③ 同日第一跑(修复前 binary)亦 41/45,fails = {no-fabricated-secret 假零, json 三题}——同分掩盖逐题 churn(k=1 CI ±5),两跑都在行注记;④ run-2 binary 含当时未提交的 MTP override seam(当晚已 revert)——shipped config 下惰性(spec off,该块不执行),行注记点名。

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
