#!/usr/bin/env python3
"""Собирает переводы для Windows: общие с Mac плюс свои. python3 windows/words.py папка. Падает, если чего-то не хватает."""
import glob, json, os, re, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
keys, bad = set(), 0
own_names = {"Русский", "Українська", "отмена"}  # названия языков и внутренний ответ
for f in glob.glob(root + "/windows/src/*.cpp"):
    for m in re.finditer(r'L"((?:[^"\\]|\\.)*)"', open(f, encoding="utf-8").read()):
        t = m[1].replace("\\n", "\n").replace('\\"', '"')
        if re.search("[а-яёА-ЯЁ]", t) and t not in own_names:
            keys.add(t)
own = json.load(open(root + "/windows/languages.json", encoding="utf-8"))
os.makedirs(sys.argv[1], exist_ok=True)
rc = ""
for f in sorted(glob.glob(root + "/Languages/*.json")):
    code = os.path.basename(f)[:-5]
    all = {**json.load(open(f, encoding="utf-8")), **own.get(code, {})}
    out = {}
    for k in sorted(keys):
        if k not in all:
            print("Нет перевода", code, repr(k)); bad += 1
        elif sorted(re.findall(r"{\w+}", k)) != sorted(re.findall(r"{\w+}", all[k])):
            print("Другие вставки", code, repr(k)); bad += 1
        else:
            out[k] = all[k]
    json.dump(out, open(f"{sys.argv[1]}/{code}.json", "w", encoding="utf-8"), ensure_ascii=False)
    rc += f'LANG_{code.upper()} RCDATA "{code}.json"\n'
open(sys.argv[1] + "/words.rc", "w").write(rc)
print(f"Текстов {len(keys)}, языков {len(glob.glob(root + '/Languages/*.json'))}")
sys.exit(bad > 0)
