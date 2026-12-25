# 在一个文件夹里找不该公开的字样（单字节和 UTF-16 都查），有就列出是哪个文件。
import os
import sys

needles = [text.encode(code) for text in sys.argv[2:] for code in ("utf-8", "utf-16-be", "utf-16-le")]
for root, _, files in os.walk(sys.argv[1]):
    if ".fseventsd" in root:
        continue
    for name in files:
        path = os.path.join(root, name)
        if not os.path.islink(path):
            with open(path, "rb") as file:
                data = file.read()
            count = sum(data.count(needle) for needle in needles)
            if count:
                print(os.path.relpath(path, sys.argv[1]), count, "处")
