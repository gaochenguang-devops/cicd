#!/usr/bin/env python3
"""查 Nexus 里 sonar-maven-plugin 可用版本"""
import base64
import json
import urllib.request

NEXUS = "http://10.109.163.229:8081"
USER = "svc-jenkins"
PWD = "__NEXUS_SVC_PASS__"

token = base64.b64encode(f"{USER}:{PWD}".encode()).decode()
req = urllib.request.Request(
    NEXUS + "/service/rest/v1/search?repository=maven-public&group=org.sonarsource.scanner.maven&name=sonar-maven-plugin",
    headers={"Authorization": "Basic " + token})
with urllib.request.urlopen(req, timeout=30) as r:
    data = json.loads(r.read())
items = [i["version"] for i in data.get("items", [])]
print("versions:", sorted(set(items)))