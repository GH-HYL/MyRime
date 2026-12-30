# 万象 PRO 个人配置说明

小鹤双拼 + 富贵码（间接辅助码），Rime / 小狼毫。

## 脚本（scripts/）

| 文件 | 用途 |
|---|---|
| `trim_jichu.py` | 以 `dicts/jichu.pro.dict.yaml` 为源生成 `dicts/jichu.trim.dict.yaml`，按脚本内 `THRESHOLD` 过滤词条（0 = 全量） |
| `apply_sequence_store.py` | 幂等检查/修复 `lua/wanxiang/super_sequence.lua` 的存储挂接（接 `lua/sequence_store.lua` → `sequence.tsv`）；词库/上游更新后跑一次 |

词库辅码由富贵码仓库 `D:\Desktop\Code\FuZhuMa\tools\apply_fugui_aux.py` 改写（读该仓库 `码表/富贵码-v0.7.txt`，写本目录 `dicts/`）。

更新流程见 `万象pro词库更新.md`。

## 词库更新（万象pro词库更新.md）

下载万象正式版墨奇辅助包 → 覆盖 `dicts/` 和 `version.txt` → 在富贵码仓库跑 `tools/apply_fugui_aux.py` → 跑 `trim_jichu.py` → 部署。

## 配置文件

| 文件 | 用途 |
|---|---|
| `default.custom.yaml` | 全局个人设置：启用方案、方案面板、逗号/句号翻页、小键盘映射 |
| `wanxiang_pro.custom.yaml` | 万象 PRO 个人补丁：默认英文、小鹤双拼 + 富贵码转写、候选数、快捷键等 |
| `my_algebra.yaml` | 富贵码转写规则（分隔符 `;`），独立于万象方案，升级不被覆盖 |
| `custom_phrase.dict.yaml` | 手写固定短语 / 自造词 / 任意简码 / 多行或动态宏（自用，勿被上游覆盖）；排序已不靠它 |
| `sequence.tsv` | 个性化排序状态（置顶/上移/下移/重置），`Ctrl+H/J/K/L` 自动维护，随 git 追踪，可直接手改 |
| `lua/sequence_store.lua` | 排序状态的文本存储层（替代 `sequence.userdb`；首次运行会从旧库只读导入一次） |
| `lua/wanxiang/local_stats_store.lua` | 扩展统计存储层：设备 ID/日期/统计库读取，与 `input_statistics.lua` 共用 `stats.userdb` |
| `lua/wanxiang/local_stats_hook.lua` | 扩展统计采集钩子（processor P + filter F）：翻页、位次、退格、反筛、上屏耗时、数字/英文直出速度、字符分类等 |
| `wanxiang_pro.dict.yaml` | 方案导入的词库清单（`import_tables`） |
| `wanxiang_pro.schema.yaml` | 方案主体（上游文件；本地停用了简码与拆字/笔画反查，并挂载 `local_stats_hook` 的 P/F 两行） |
| `weasel.custom.yaml` | 小狼毫外观：候选项竖排 |

## 常用配置项（都在 wanxiang_pro.custom.yaml）

| 配置 | 当前值 | 含义 |
|---|---|---|
| `switches/@0/reset` | `1` | 默认英文状态 |
| `speller/algebra` | 小鹤双拼 + `my_algebra:/aux_semicolon` + 26jian | 双拼 + 富贵码转写 |
| `menu/page_size` | `5` | 每页候选 5 个 |
| `grammar` | `null` | 关闭语法模型整句重排 |
| `abbrev_phrase/max_candidates` | `0` | 关闭公共简码 |
| `super_tips/tips_key` | `backslash` | `\` 看辅码/拆字/错词提示 |
| `super_sequence/up` / `down` / `reset` / `pin` | `Control+k` / `Control+j` / `Control+l` / `Control+h` | 候选上移 / 下移 / 重置 / 置顶 |

常用按键：F4 方案面板；`;` 后接富贵辅码（如 `uz;uu` = 授）；`` ` `` 跨字辅筛 / 富贵码反查；`,` `.` 翻页。

## 个性化排序（sequence.tsv）

万象 `super_sequence.lua` 原来的置顶 / 上下调序状态存在 `sequence.userdb/`（二进制 LevelDB，不进 git）。现在改存 `sequence.tsv`：

- 每行 `编码<TAB>词<TAB>位置`（1 = 最前，范围 1~500）；删掉某行 = 该词回到词库自然位置。`Ctrl+H` 置顶、`Ctrl+J` 下移、`Ctrl+K` 上移、`Ctrl+L` 重置照常使用，改完立即生效，不用重新部署。把词调到恰好等于自然位置时原算法不写行（已有记录会删掉），与原行为一致。编码是按键时的完整输入：带 `;` 富贵辅码时记录形如 `uzqr;uu	授权	1`。
- 挂接只有两行：`lua/wanxiang/super_sequence.lua` 顶部 `require("sequence_store")`，`get_sequence_state` 里 `sequence_store.open(db_name)`。上游覆盖后执行 `python scripts/apply_sequence_store.py` 补回（幂等）。
- 首次运行时从旧 `sequence.userdb/` 只读导入一次；此后只认 `sequence.tsv`，旧库可留作备份。
- 手改 `sequence.tsv` 后重启小狼毫服务或切一次方案生效；换机带上该文件即可，重新部署/更新词库不影响它。
- 更新词库步骤与注意事项见 `万象pro词库更新.md`。

## 输入统计扩展（stats.userdb）

原 `lua/wanxiang/input_statistics.lua` 的 `/rtj /ztj /ytj /ntj /tj /btj /htj` 查询保留，新增指标并入同一份仪表盘，不新增触发词。扩展数据写进同一个 `stats.userdb`，键为 `statistics/day/<YYYYMMDD>/ext \t <8位设备ID>`，值 `v1|短名=值|...`（每设备每天打包一条），旧历史没有 ext 时新指标显示 `--` 或“暂无（新采集）”。

新增统计口径：

- 日均字数 / 日均上屏：按**有输入的天**平均（有上屏或扩展活动记录的自然日；没输入的天不算）。
- 最高产单日：按自然日汉字数最高，带日期；每次上屏 = 字数/上屏次数、编码按键数/上屏次数。
- 首选率：原始总排名第 1 的提交 ÷ 上屏次数（翻页后选中不算首选）；位次分布按 1/2/3/4/5/6+ 排名，用与字词分布相同的条形图对比。
- 翻页率：本次上屏前翻过页记 1 次（多次翻页也算 1）÷ 上屏次数。
- 反筛率：反引号 `` ` `` 进入反筛且后面至少跟 1 个字母键的提交 ÷ 上屏次数（同一次提交多次反筛算 1）。
- 退格率 = 退格键次数 ÷ 总编码按键数；改错率 = 上屏前有退格的提交 ÷ 上屏次数。
- 上屏耗时：从本次编码第一个字符键到上屏结束（含犹豫/退格）÷ 本次上屏汉字数，秒/字；异常过滤：总耗时 >15 秒或每字 >8 秒丢弃、非正耗时丢弃。
- 非中文占比：按输出字符统计英文/数字/符号；中英混合 = 汉字提交中同时含字母或数字的提交 ÷ 上屏次数。
- 数字直出速度：`0-9` 连续组，至少连续 4 位才计入，单位位/秒；`.` 不断组但不计位且计时包含；其他键打断；相邻数字/`.` 间隔 >5 秒算空闲打断；单组 >15 秒、<200 毫秒或折算 >15 位/秒的异常样本丢弃；候选菜单打开时的数字是选词，不算数字直出。中文输入状态输入 `192.168.1.1` 时，`punctuator` 的 `digit_separators` 会在 `.` 后产生一个只有分隔符、无候选菜单的临时 composition（随后以 `.1` 提交），该数字仍按同一数字组计入速度与字符分类，不重复计数字符。
- 英文直出速度：英文输入状态直出不唤起候选栏的连续字母组，至少连续 4 个字母才计入，单位字符/秒；同样 5 秒空闲/15 秒单组上限、<200 毫秒或 >15 字符/秒异常样本丢弃。
- 排版：`每次上屏 字/键`、数字速度、英文速度放在“核心效率”；“日均与单日”仅在有输入天数 >1 时显示（只有 1 天时日均等于总量，避免和“综合数据”重复）；位次分布与字词分布同样用条形对比。

扩展采集由 `local_stats_hook.lua` 完成（P 挂 processors 最前、F 挂 uniquifier 之后），原有 `input_statistics.lua` 的统计写入保持不变。上游更新注意：正常更新只覆盖 `dicts/`/`version.txt` 不影响这些文件；若整包覆盖 `lua/wanxiang/`，`input_statistics.lua` 会丢掉本地扩展聚合/仪表盘代码，需从 git 恢复（`git checkout -- lua/wanxiang/input_statistics.lua`）并确认 `local_stats_store.lua`、`local_stats_hook.lua` 仍在；`wanxiang_pro.schema.yaml` 被覆盖时补回两行挂载（见 `万象pro词库更新.md`）。详细注意事项写到 `万象pro词库更新.md`。

## 其他

- `dicts/mingren.pro`、`dicts/yiren.pro`、`wanxiang_reverse.*`、`wanxiang_abbrev.*`、`dicts/abbrev.dict.yaml`：已停用，文件保留。