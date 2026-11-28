---
status: accepted
date: 2026-11-28
---

# 读路径只支持 libgit2:移除 CLI 读后端与降级路径

ADR-0002 的混合后端为每个已迁移的读操作保留两套实现(并行后端模块 + 模块能力表 + auto 降级),CLI 是"一等公民"的回退路径。实测表明这套双实现是冷启动慢的结构性原因:没有 libgit2 的机器上,状态页首轮刷新起 23 个 git 进程,其中 `update_branch_information` 的 12 个首尾相接(每个都等上一个返回);进程启动被安全软件拖慢到每次 0.5s 时冷启动 7.1s,并随延迟线性增长。同一路径在装了 libgit2 的机器上只起 2–3 个进程、1.2s。本 fork 的定位是自用,不再承担上游"零原生依赖"的承诺,因此把 libgit2 从"可选加速"改为硬依赖,换掉整套双实现。

## Decision

1. **libgit2 成为硬依赖**:系统 libgit2 1.7–1.9(经 `git_libgit2_version()` 门控,ADR-0001)是运行前提。探测失败时 `neogit.open` / `neogit.action` 报错并提示安装命令或 `libgit2_path`,不再回退;所有 FFI 入口(`git2.open_repo`)在库缺失时抛出同一条说明,而不是深处的 ffi.load 失败。`git_backend` 配置(auto/libgit2/cli)与 `:NeogitBackendStats` 移除,`libgit2_path` 保留。
2. **读路径与 index 写只有一套实现**:status、branch 状态/当前分支/列表、近期 log、revspec 解析、stash 列表、describe、config 读、refs/remote 列表,以及 stage/unstage/hunk 正向 apply/`checkout -- file`,在模块内直接调用 `lib/git/libgit2/*`。对应的 CLI 实现、`backend.lua` 能力表、twin 分发器(`libgit2.twin`)、运行时降级日志与 `backend_stats` 全部删除。
3. **"返回 nil = 放弃"的回退约定取消**:过去靠它触发回退的合法空结果改为正式处理——无 tag 的仓库不再为 `describe` 起进程,仓库打不开时返回中性答案(无分支 / 空状态 / 失败的 GitResult),config 的无值键由原生迭代器处理。
4. **写路径边界不变**(ADR-0002):commit、切分支、stash 写、push/fetch/pull、rebase/merge 等一切写命令与交互流程永久走 git CLI。长尾读——diff、reflog、带过滤条件或路径限定的 log、`show`、`for-each-ref` 富格式、仓库发现(`rev-parse`)——同样留 CLI:它们的 CLI 实现是唯一实现,不是降级路径。
5. 刷新模型(ADR-0004:每周期重开 Repository、同步 FFI、任务边界取消)不变。`update_branch_information` 等任务因此成为纯同步调用。

## Consequences

- 没装 libgit2 的环境(含 Windows,默认不带该库)插件不可用;README 与 `doc/neogit.txt` 写明依赖与安装方式。
- libgit2 任务失败不再静默降级:任务在改动状态前抛错,错误作为刷新任务失败暴露,上一次的状态留在屏幕上。这是有意的"失败要响"。
- 去掉回退后暴露并修掉了两个此前被 CLI 兜底掩盖的缺陷:libgit2 状态扫描把冲突文件同时列为"已暂存 M"(git 只输出一条 `u` 记录);vendored `Config:entries()` 对无值配置键调 `ffi.string(NULL)`,实测在本机 LuaJIT 上是段错误。
- CI 去掉 CLI 对照腿与差分守护;读路径的行为由夹具测试(`parser_fixtures_spec`,已改指向 libgit2 实现)与以真实 git 命令为基准的对等测试(`libgit2_twins_spec`)守护。
- 代码量:生产代码 30 个文件 +375/−1344(净 −969 行),测试 9 个文件净 −305 行,CI 与文档净 −47 行。
- 证据:冷启动实测(慢 git 垫片,每次进程启动加 500ms,同一仓库):CLI 后端 23 个进程 / 7.1s;libgit2 后端(重构前)3 个进程 / 1.2s;本 ADR 落地后 2 个进程 / 1.2s(剩余 = 仓库发现 + ascii 图形)。
