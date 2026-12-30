#!/usr/bin/env python3
r"""按权重裁剪万象基础词库，生成 dicts/jichu.trim.dict.yaml。

规则：
- 头部（--- 之前、含 --- / ... 的 YAML 声明）原样保留，仅把 name 改成 jichu.trim
- 正文行：3 列且权重为整数 -> 权重 >= 阈值才保留
- 缺列 / 权重非数字的瑕疵行 -> 原样保留（仅 12 行，不做判断）
- 注释行、空行原样保留

用法（必须在 Rime 用户目录下执行，因为路径是相对当前目录的）：
    cd %APPDATA%\Rime
    python scripts\trim_jichu.py

改完阈值后需重新部署才会生效：
    WeaselDeployer.exe /deploy
（Git Bash 里要写成 MSYS2_ARG_CONV_EXCL='*' ./WeaselDeployer.exe /deploy，
  否则 /deploy 会被转换成路径，导致弹出「方案选单设定」）
"""
import os
import sys

SRC = "dicts/jichu.pro.dict.yaml"
DST = "dicts/jichu.trim.dict.yaml"
THRESHOLD = 0

if not os.path.exists(SRC):
    sys.exit(f"找不到 {SRC}，请在 Rime 用户目录下执行：python scripts/trim_jichu.py")

with open(SRC, encoding="utf-8") as f:
    lines = f.read().split("\n")

header = []
body_start = None
for i, ln in enumerate(lines):
    header.append(ln)
    if ln.strip() == "...":
        body_start = i + 1
        break
if body_start is None:
    sys.exit("找不到 YAML 头部结束标记 ...")

header = ["name: jichu.trim" if ln.strip().startswith("name:") else ln for ln in header]

kept, dropped, passthrough = [], 0, 0
for ln in lines[body_start:]:
    if not ln.strip() or ln.startswith("#"):
        kept.append(ln)
        continue
    parts = ln.split("\t")
    if len(parts) == 3 and parts[2].isdigit():
        if int(parts[2]) >= THRESHOLD:
            kept.append(ln)
        else:
            dropped += 1
    else:
        kept.append(ln)
        passthrough += 1

with open(DST, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(header + kept))

print(f"阈值 >= {THRESHOLD}")
print(f"保留 {len(kept)} 行，丢弃 {dropped} 条，瑕疵行原样保留 {passthrough} 条")
print(f"输出 -> {DST}")
