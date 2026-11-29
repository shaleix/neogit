---
status: accepted
date: 2026-11-29
---

# 冷启动零进程:仓库发现改进进程内,默认图形改为 unicode

ADR-0005 之后,状态页冷启动只剩两个 git 进程:仓库发现(`git rev-parse`)和 ascii 提交图形(`git log --graph`)。慢 git 垫片下(每次进程启动加 500ms)内容要到 1.17s 才出现,而窗口本身约 50ms 就已上屏——其余全是等进程。图形样式设为 unicode 时只剩发现这一个进程,0.65s;发现之后的整轮刷新在进程内约 48ms。也就是说,冷启动的等待几乎完全来自进程启动,而这两个进程要的信息 libgit2 都有。

## Decision

1. **Repository Discovery 在进程内完成**。`cli.repo_info` 改用 `git_repository_open_ext`(无标志,不带 ceiling dirs)从起始目录向上搜索,由结果派生原来 `rev-parse` 给出的四个字段:
   - 打不开、workdir 为空(bare 仓库)、或起始目录落在 git 目录内部,一律按"不是仓库"处理——与 `rev-parse` 整条命令失败时的现状相同。
   - 其余情况 `worktree_root` / `worktree_git_dir` / `git_dir` 取 `git_repository_workdir` / `git_repository_path` / `git_repository_commondir` 并去掉尾部 `/`,`inside` 为 true。

   与 git 的一致性依据:12 类目录布局的对照实验(普通仓库的根与子目录、符号链接路径、linked worktree、子模块、含空格与非 ASCII 的路径、非仓库目录逐字段一致),固化为 `tests/specs/neogit/lib/repo_discovery_spec.lua`,以真实 `rev-parse` 为基准长期比对;读 libgit2 1.9.1 源码确认,无标志的搜索在文件系统边界停下(`find_repo_traverse` 比对设备号),并做与 `safe.directory` 相同的属主校验(`validate_ownership`)。所有调用 `repo_info` 的入口(`neogit.open` / `neogit action` / worktree 路径查询)一并受益。
2. **环境里有 git 发现相关变量时仍起 `rev-parse` 进程**:`GIT_DIR`、`GIT_WORK_TREE`、`GIT_COMMON_DIR`、`GIT_CEILING_DIRECTORIES`、`GIT_DISCOVERY_ACROSS_FILESYSTEM`、`GIT_CONFIG_COUNT`、`GIT_CONFIG_GLOBAL`、`GIT_CONFIG_SYSTEM`、`GIT_CONFIG_NOSYSTEM`。libgit2 在这些场景与 git 不一致:`FROM_ENV` 标志只在路径为空时才读 `GIT_DIR`,对 `GIT_WORK_TREE` 的处理不同,不支持 `GIT_COMMON_DIR`;`GIT_CONFIG_*` 指向的配置只在 `FROM_ENV` 下才读(`GIT_CONFIG_COUNT` 完全不读),而它们能改变 `core.worktree`、`core.bare` 和 `safe.directory`。原则是 libgit2 复现不了的场景一律交给真 git。这条分支是同步调用,会阻塞到进程返回,不为它保留两阶段打开。
3. **相信 libgit2 的否定结果**。libgit2 判定"不是仓库"时直接提示 Initialize,不再让真 git 复核。对照测试是这条路径的正确性保障。
4. **删除两阶段打开**。仓库发现同步完成后才创建状态页:先启动刷新波,再开窗口——刷新波已结束就直接带内容渲染,否则显示占位并走 Progressive Reveal(`docs/adr/0002`)。临时仓库实例、异步发现、`bind_repository` 及其推迟的 watcher / auto-fetch 注册全部移除,这些回到 `open()` 里直接执行。刷新波可能在窗口存在之前就结束(纯进程内的波在启动处同步跑完):它的收尾(发 `StatusRefreshed`)推迟到窗口创建之后,事件永远不会早于它所描述的窗口。
5. **`graph_style` 默认值由 `ascii` 改为 `unicode`**。unicode 是进程内生成;`ascii` 仍可显式选择,照旧起进程。Log 弹窗因此不再出现 `-c`(Show graph in color)开关:颜色只对 git 生成的图形和 kitty 样式有意义。
6. **范围限于打开路径**(仓库发现 + 首轮刷新)。光标移到文件上时的 diff 预览、打开后的后台 auto-fetch、Log 与 Commit 视图照旧起进程,另行立项。
7. 刷新模型(ADR-0004)与写路径边界(ADR-0005 第 4 条)不变;其中"仓库发现(`rev-parse`)留 CLI"一句由本 ADR 取代——无环境变量时 libgit2 是唯一实现,有环境变量时 `rev-parse` 是唯一实现,两者不是互为降级。

## Consequences

- 慢 git 环境下冷启动从 2 个进程降到 0 个。实测(同一慢 git 垫片,每次进程启动加 500ms):`open()` 返回时 buffer 已是完整内容,约 63ms(其中发现加刷新波约 22ms),首次屏幕检查约 109ms;改动前 2 个进程、内容 1.17s。显式选 `ascii` 时剩 1 个进程(图形),占位显示到约 0.63s;auto-fetch 的 `git fetch` 在内容上屏之后才于后台启动。
- 快机器上首帧晚约 30ms:发现改为同步,窗口要等刷新波起步。换来的是不再有占位符闪现,横幅脉冲只在真有内容要等时出现。
- 环境里带上述变量的用户仍起 1 个进程,且同步阻塞(安全 hook 下约 2s)。这组变量多见于测试框架和构建沙箱。
- `git_dir` 经符号链接路径进入仓库时是物理路径(如 `/real/.git`),旧实现给的是符号链接那条路(如 `/link/.git`),两者是同一目录;`worktree_root` 与 `worktree_git_dir` 新旧都是物理路径,现在三者一致。代码里没有对 `git_dir` 做字符串比较的地方。
- libgit2 与 git 的差异不再有 CLI 兜底:对照测试长期守护,libgit2 升级若改变发现行为会在这里报警。跨文件系统边界一项只有源码依据——测试环境造不出挂载点,未纳入对照测试。
- "不是仓库"的误判不再被兜底:后果是看到 Initialize 提示,拒绝即可,无破坏性。
- 在仓库外登记过的 `Repo` 实例(状态栏集成在非仓库目录下查询 `git.repo` 就会留下一个)以前是空壳,现在在发现缓存被作废后再次访问时原地补全;`git init` 之后不再卡在空壳上。
- 显式设置 `graph_style = "ascii"` 的用户外观不变;未设置的用户会看到 Recent Commits 与 Log 视图里的 `*` 变为 `•`。
- 测试套件的 git 配置隔离从 `GIT_CONFIG_GLOBAL=/dev/null` 改为一次性 `HOME` + `XDG_CONFIG_HOME`:前者命中上面的回退规则,会让整套测试都走进程分支、新的默认路径反而没有覆盖。回退分支由专门的用例覆盖(进程内设环境变量,以及子进程继承)。
- 落地时顺带发现并修掉三个此前就有的缺陷,均在 HEAD 上复现确认:弹窗路径(`:Neogit <popup>`)和状态页的 InitRepo 流程在 `git init` 之后没有作废"不是仓库"的缓存,前者让弹窗拿到一个空仓库,后者让状态页永远停在加载占位上;状态页 buffer 在刷新波进行中被关掉(`bufhidden=wipe`)时,晚到的回调去重绘已失效的 buffer 并抛 `Invalid buffer id`。
- 两阶段打开相关测试改写为单阶段;Progressive Reveal(`docs/adr/0002`)建在本 ADR 之上。
