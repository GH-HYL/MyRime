#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把万象上游的 super_sequence.lua 的存储层挂到 sequence_store（sequence.tsv）。

背景：个性化排序改存 Rime 用户目录下的 sequence.tsv（纯文本、可 git 追踪），
需要把 lua/wanxiang/super_sequence.lua 的 get_sequence_state 里一行
    local db = userdb.LevelDb(db_name)
换成
    local db = sequence_store.open(db_name)
并在文件顶部补一行 require("sequence_store")。

本脚本是幂等的：已经打过补丁就直接跳过。
上游词库/脚本更新若覆盖了 lua/wanxiang/super_sequence.lua，重新执行本脚本即可
把补丁补回；若上游结构变化导致锚点找不到，会报错退出，不会瞎改。

用法（在 Rime 用户目录下）：
    python scripts/apply_sequence_store.py          # 打补丁 / 检查已打
    python scripts/apply_sequence_store.py --check  # 只检查，不改文件；未打补丁时退出码 1
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "lua" / "wanxiang" / "super_sequence.lua"
STORE_FILE = ROOT / "lua" / "sequence_store.lua"

RE_REQUIRE_ANCHOR = re.compile(
    r'^(local\s+userdb\s*=\s*require\(\s*["\']wanxiang/userdb["\']\s*\).*)$',
    re.MULTILINE,
)
RE_REQUIRE_PATCHED = re.compile(
    r'^local\s+sequence_store\s*=\s*require\(\s*["\']sequence_store["\']\s*\)',
    re.MULTILINE,
)
RE_DB_ANCHOR = re.compile(
    r'^([ \t]*)local\s+db\s*=\s*userdb\.LevelDb\(\s*db_name\s*\)[ \t]*(?:--.*)?$',
    re.MULTILINE,
)
RE_DB_PATCHED = re.compile(
    r'^[ \t]*local\s+db\s*=\s*sequence_store\.open\(\s*db_name\s*\)',
    re.MULTILINE,
)

REQUIRE_PATCH_LINE = (
    'local sequence_store = require("sequence_store")'
    "  -- sequence_store: 排序状态改存 sequence.tsv（见 scripts/apply_sequence_store.py）"
)
DB_PATCH_TEMPLATE = r"\1local db = sequence_store.open(db_name)  -- sequence_store: 原为 userdb.LevelDb(db_name)"


def main() -> int:
    ap = argparse.ArgumentParser(description="把 super_sequence.lua 的存储层挂到 sequence_store")
    ap.add_argument("--check", action="store_true", help="只检查是否已打补丁，不修改文件")
    args = ap.parse_args()

    if not STORE_FILE.exists():
        print(f"[ERROR] 缺少 {STORE_FILE.relative_to(ROOT)}，无法挂接 sequence_store", file=sys.stderr)
        return 1
    if not TARGET.exists():
        print(f"[ERROR] 找不到 {TARGET.relative_to(ROOT)}", file=sys.stderr)
        return 1

    original = TARGET.read_text(encoding="utf-8")
    text = original

    # 1) require("sequence_store")
    if RE_REQUIRE_PATCHED.search(text):
        require_state = "already"
    else:
        m = RE_REQUIRE_ANCHOR.search(text)
        if not m:
            print(
                "[ERROR] 在 super_sequence.lua 里找不到锚点 "
                'local userdb = require("wanxiang/userdb")，'
                "上游可能改过结构，请先人工确认再挂接",
                file=sys.stderr,
            )
            return 1
        text = text[: m.end()] + "\n" + REQUIRE_PATCH_LINE + text[m.end():]
        require_state = "patched"

    # 2) sequence_store.open(db_name)
    if RE_DB_PATCHED.search(text):
        db_state = "already"
    else:
        m = RE_DB_ANCHOR.search(text)
        if not m:
            print(
                "[ERROR] 在 super_sequence.lua 里找不到锚点 "
                "local db = userdb.LevelDb(db_name)，"
                "上游可能改过结构，请先人工确认再挂接",
                file=sys.stderr,
            )
            return 1
        # 用函数替换避免反斜杠转义问题
        text = text[: m.start()] + m.expand(DB_PATCH_TEMPLATE) + text[m.end():]
        db_state = "patched"

    changed = text != original
    if args.check:
        if changed:
            print("[CHECK] 尚未打 sequence_store 补丁，请执行：python scripts/apply_sequence_store.py")
            return 1
        print("[CHECK] sequence_store 补丁已就位")
        return 0

    if changed:
        TARGET.write_text(text, encoding="utf-8", newline="\n")
        print(
            "[OK] 已更新 lua/wanxiang/super_sequence.lua（"
            f"require: {require_state}, db: {db_state}）"
        )
    else:
        print("[OK] sequence_store 补丁已就位，无需修改")
    return 0


if __name__ == "__main__":
    sys.exit(main())