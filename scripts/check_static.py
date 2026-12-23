#!/usr/bin/env python3
"""Static checks that run without hvigor (CI + local).

- string resources: base/zh_CN/en_US parse, same key set, no duplicates
- every T()/TF() key used in ets exists in resources
- no hard-coded Chinese string literals in ets code (comments excluded)
- version consistency: AppScope/app.json5 vs oh-package.json5 vs
  entry/oh-package.json5 vs APP_VERSION in ApiClient.ets
- build-profile.json5 has a single products section; release obfuscation on
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
failures = []


def check(cond, msg):
    if not cond:
        failures.append(msg)


tables = {}
for loc in ("base", "zh_CN", "en_US"):
    p = ROOT / f"entry/src/main/resources/{loc}/element/string.json"
    data = json.loads(p.read_text())
    names = [x["name"] for x in data["string"]]
    check(len(names) == len(set(names)), f"{loc}: duplicate string keys")
    tables[loc] = set(names)
check(tables["base"] == tables["zh_CN"] == tables["en_US"],
      "string key sets differ across base/zh_CN/en_US")

used = set()
han_lit = re.compile(r"'([^'\n]*[\u4e00-\u9fff][^'\n]*)'|\"([^\"\n]*[\u4e00-\u9fff][^\"\n]*)\"")
for f in sorted((ROOT / "entry/src").rglob("*.ets")):
    for i, line in enumerate(f.read_text(errors="ignore").splitlines(), 1):
        for m in re.finditer(r"\bTF?\('([a-z0-9_]+)'", line):
            used.add(m.group(1))
        s = line.strip()
        if s.startswith("//") or s.startswith("*") or s.startswith("/*"):
            continue
        for m in han_lit.finditer(line):
            v = m.group(1) or m.group(2)
            # AiLabel.ets 的中文是 AI 生成合规标识常量（与英文常量成对，
            # 按界面语言二选一），不是未国际化的界面文案，豁免。
            if f.name == "AiLabel.ets":
                continue
            failures.append(f"hard-coded Chinese literal {f.relative_to(ROOT)}:{i}: {v!r}")
missing = used - tables["base"]
check(not missing, f"T()/TF() keys missing from resources: {sorted(missing)}")

app = (ROOT / "AppScope/app.json5").read_text()
version_name = re.search(r'"versionName":\s*"([^"]+)"', app).group(1)
for rel in ("oh-package.json5", "entry/oh-package.json5"):
    v = json.loads((ROOT / rel).read_text())["version"]
    check(v == version_name, f"{rel} version {v} != app.json5 {version_name}")
api = (ROOT / "entry/src/main/ets/common/ApiClient.ets").read_text()
check(f"APP_VERSION: string = '{version_name}'" in api,
      "APP_VERSION in ApiClient.ets does not match app.json5")

root_bp = (ROOT / "build-profile.json5").read_text()
check(root_bp.count('"products"') == 1, "root build-profile.json5 must have one products section")
entry_bp = (ROOT / "entry/build-profile.json5").read_text()
check('"enable": true' in entry_bp, "release obfuscation must be enabled in entry/build-profile.json5")
check((ROOT / "entry/obfuscation-rules.txt").exists(), "entry/obfuscation-rules.txt missing")
check((ROOT / "docs/privacy-policy.md").exists(), "docs/privacy-policy.md missing")

if failures:
    print("STATIC CHECKS FAILED:")
    for f in failures:
        print(" -", f)
    sys.exit(1)
print(f"static checks ok: {len(tables['base'])} string keys, {len(used)} T()/TF() keys used, version {version_name}")
