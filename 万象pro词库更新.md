# 万象 Pro 词库更新

## 来源
- 下载：https://github.com/amzxyz/rime-wanxiang/releases → 最新正式版 → `rime-wanxiang-moqi-fuzhu.zip`（墨奇辅助版）
- 只取包内 `dicts/` 和 `version.txt`

## 覆盖
- 覆盖：`dicts/zi.pro`、`jichu.pro`、`cuoyin.pro`、`duoyin.pro`、`diming.pro`、`mingren.pro`、`yiren.pro`（.dict.yaml）、`version.txt`
- 不覆盖：`custom_phrase.dict.yaml`、`wanxiang_pro.custom.yaml`、`wanxiang_pro.schema.yaml`、`my_algebra.yaml`、`default.custom.yaml`、`weasel.custom.yaml`、`scripts/`、`lua/sequence_store.lua`、`sequence.tsv`、`lua/wanxiang/local_stats_store.lua`、`lua/wanxiang/local_stats_hook.lua`、`lua/word_counter.lua`
- 如果哪次不是只取 `dicts/`/`version.txt`，而是整包覆盖了 `lua/wanxiang/`：`super_sequence.lua` 上的存储挂接会被冲掉，必须执行下面第 4 步的 `apply_sequence_store.py` 把它补回来（仍只改那两行，不影响其他上游改动）。同时 `input_statistics.lua` 会被上游原版覆盖，必须从 git 恢复本地统计扩展版（见下方“输入统计扩展”）；`local_stats_store.lua`、`local_stats_hook.lua` 是独立新增文件，若整包覆盖把这两个文件删了，也要从 git 恢复。`wanxiang_pro.schema.yaml` 被覆盖时重新补两行挂载（见下方）。

## import_tables（`wanxiang_pro.dict.yaml`）
- 启用：`zi.pro`、`jichu.trim`、`cuoyin.pro`、`duoyin.pro`、`diming.pro`
- 停用、文件保留：`mingren.pro`、`yiren.pro`
- `jichu.pro` 只作裁剪源，不导入

## 步骤

1. 覆盖 `dicts/` 与 `version.txt`（Rime 用户目录）
2. 在富贵码仓库跑 `python tools/apply_fugui_aux.py`（读 `码表/富贵码-v0.7.txt`，默认写 `%APPDATA%/Rime/dicts/`）
3. `python scripts/trim_jichu.py`（Rime 用户目录；阈值改脚本里的 `THRESHOLD`）
4. `python scripts/apply_sequence_store.py`（Rime 用户目录；幂等：已挂接就跳过；上游覆盖过 `super_sequence.lua` 会自动补回；锚点对不上会报错提示人工确认）
5. `"C:\Program Files\Rime\weasel-0.18.0\WeaselDeployer.exe" /deploy`

## 个性化排序状态（`sequence.tsv`，替代旧的 `sequence.userdb`）
- 排序状态现在只存 `sequence.tsv`（Rime 用户目录根下，纯文本，随 git 追踪），由 `lua/sequence_store.lua` 读写。
- 挂接：`lua/wanxiang/super_sequence.lua` 的 `get_sequence_state` 里 `local db = sequence_store.open(db_name)`（原 `userdb.LevelDb(db_name)`），顶部多一行 `require("sequence_store")`；由 `scripts/apply_sequence_store.py` 固化/修复。
- 格式：每行 `编码<TAB>词<TAB>位置`，位置 1=最前、范围 1~500；删掉某行即该词回到词库自然位置（等价重置）。快捷键 `Ctrl+H` 置顶 / `Ctrl+J` 下移 / `Ctrl+K` 上移 / `Ctrl+L` 重置照常使用，结果直接写进该文件，立即生效，不需要重新部署。注意 `super_sequence` 原有规则：把某个词调到恰好等于它的自然位置时不会写行（已有记录会被删掉），因为效果与自然顺序相同。
- 记录的编码是按键时的完整输入（与原 `super_sequence` 一致）：用富贵码辅码时形如 `uzqr;uu	授权	1`，只对该完整编码生效；纯拼音置顶记录的是纯编码。
- 手改 `sequence.tsv`：不用重新部署；运行中的小狼毫有按编码的缓存，改完重启小狼毫服务或切一次方案最稳（按一下该编码的排序快捷键也会强制重读）。
- 首次切换：`sequence.tsv` 不存在且存在旧 `sequence.userdb/` 时，`sequence_store.lua` 会从旧库只读导入一次全部有效记录并生成该文件；若旧库存在但暂时读不到（被占用等），本次不会生成空文件，下次打开继续重试，不会丢旧记录。之后只认 `sequence.tsv`，旧 `sequence.userdb/` 不再读写。旧库会经过只读打开，Windows 下若删不掉可先重启小狼毫再删；确认没问题后可留作备份或手动删除，但切勿在删掉 `sequence.tsv` 后又留着旧库，否则会按旧库重新导入。
- 更新词库 / 重新部署 / 重启 / 换机：都不影响 `sequence.tsv`；换机时 git 里带上它，部署后排序直接生效。不要删除或覆盖它。
- 词库更新后，若记录里的 `(编码, 词)` 在新词库已不存在，该行变成悬空记录：不报错、不影响其他候选，位置按现存候选钳制；词以后回来会再生效，介意可手动删行。
- `custom_phrase.dict.yaml` 不再承担排序，只负责手写固定短语 / 自造词 / 任意简码 / 多行或动态宏；它的改动仍需重新部署才生效，词库更新照旧不覆盖它。
- 首次更新前建议先 `git status` 看 `sequence.tsv` 是否有未提交的快捷键改动，跟本次词库改动分开提交更清楚。

## 输入统计扩展（本地改动，注意保留）

原 `lua/wanxiang/input_statistics.lua` 保留 `/rtj /ztj /ytj /ntj /tj /btj /htj` 查询；扩展指标并入同一仪表盘，不新增触发词。

- 新增独立文件：`lua/wanxiang/local_stats_store.lua`（设备 ID/日期/LevelDB 公共层，与 `input_statistics.lua` 共用 `stats.userdb`）、`lua/wanxiang/local_stats_hook.lua`（processor P 按键采集 + filter F 候选顺序兜底采集）。
- 修改上游文件：`lua/wanxiang/input_statistics.lua`（新增 ext 解析/聚合、日均/最高产单日/位次/翻页/反筛/退格/上屏耗时/码长/非中文/数字英文速度等仪表盘段落）；`wanxiang_pro.schema.yaml`（仅两行挂载）：
  - processors 最前：`- lua_processor@*wanxiang.local_stats_hook*P`
  - filters 的 `uniquifier` 之后：`- lua_filter@*wanxiang.local_stats_hook*F`
- 数据写入同一个 `stats.userdb`：`statistics/day/<YYYYMMDD>/ext \t <8位设备ID>`，值 `v1|han=..|eng=..|...`；不改旧统计键，旧历史无 ext 时新指标显示 `--`/“暂无（新采集）”。
- 口径要点（完整说明见 README）：日均按**有输入的天**（有上屏或扩展活动记录的自然日，没输入的天不算），且“日均与单日”只在该范围有输入天数 >1 时显示；首选率按原始总排名第 1 且翻页选中不算首选；翻页率一次上屏翻过页只记 1；反筛率 `` ` `` 后至少跟 1 个字母辅助码；退格率=退格键/总编码键数，改错率=上屏前有退格的提交/上屏次数；上屏耗时=首字符键到上屏结束÷汉字数（秒/字），>15 秒或每字 >8 秒丢弃；每次上屏字/键、数字/英文速度放在“核心效率”；位次分布改为与字词分布一致的条形图对比；不再采集/显示原码长分布；数字速度单位位/秒（0-9，至少连续4位，`.` 不断组不计位，其他键打断，空闲 >5 秒/单组 >15 秒/<200ms 或 >15 位/秒异常样本不计，菜单打开时数字选词不算；中文状态经 digit_separators 产生的 `.` 临时 composition 也并入同组，不重复计数字符）；英文直出速度单位字符/秒（英文状态不唤起候选栏，至少连续4个字母，同阈值，>15 字符/秒异常样本丢弃）；非中文占比按输出字符统计，中英混合按上屏次数（汉字提交同时含字母/数字）。
- 上游整包覆盖 `lua/wanxiang/` 后的恢复方法：`git checkout -- lua/wanxiang/input_statistics.lua`（恢复本地统计扩展版；如果工作区有未提交新改动先备份/先提交），并确认 `lua/wanxiang/local_stats_store.lua`、`lua/wanxiang/local_stats_hook.lua` 存在（不存在则 `git checkout --` 恢复这两个文件）。然后检查 `wanxiang_pro.schema.yaml` 的 `engine.processors` 最前有 `lua_processor@*wanxiang.local_stats_hook*P`、`engine.filters` 的 `uniquifier` 后有 `lua_filter@*wanxiang.local_stats_hook*F`，缺了就补上并部署。
- 更新词库正常流程只取 `dicts/`/`version.txt`，不会动这些 lua/schema 文件；重新部署后新采集继续累计在 `stats.userdb`，扩展指标随部署生效。旧 `stats.userdb` 保留即可，无需删除。不要为了保留统计而把 `stats.userdb` 加入 git（体积与内容不适合；扩展指标只影响本机统计）。
- 若修改阈值（数字/英文空闲 5000ms、单组上限 15000ms、上屏耗时 15000ms/每字 8000ms、64 次 flush），目前是 `lua/wanxiang/local_stats_hook.lua` 顶部常量，改后需重新部署。

## 固定配置
- 辅码：富贵码（富贵码仓库 `tools/apply_fugui_aux.py` 按 `码表/富贵码-v0.7.txt` 写入词库辅码列）
- 公共简码：关（`abbrev_phrase/max_candidates: 0`）
- 拆字/笔画反查：关（`wanxiang_reverse.dict.yaml` 保留不用，`wanxiang_lookup/data_source: ['aux']`）
- 字表 `zi.pro`：启用