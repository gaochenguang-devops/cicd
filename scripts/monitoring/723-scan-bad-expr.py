import json, io, glob, os
root = r"C:\Users\morning\Desktop\cicd\manifests\monitoring\dashboards"
bad = []
for f in sorted(glob.glob(os.path.join(root, "*.json"))):
    j = json.load(io.open(f, encoding="utf-8"))
    def walk(o):
        if isinstance(o, dict):
            e = o.get("expr")
            if isinstance(e, str) and e.count('"') % 2:
                bad.append((os.path.basename(f), e[:110]))
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
    walk(j)
print("文件数:", len(glob.glob(os.path.join(root, "*.json"))))
print("引号不配对的查询:", len(bad))
for b in bad:
    print(" ", b[0], "|", b[1].replace("\n", " "))