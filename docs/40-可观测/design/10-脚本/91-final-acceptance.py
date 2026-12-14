import json,urllib.request,urllib.parse
def q(e):
    u="http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query?"+urllib.parse.urlencode({"query":e})
    r=json.load(urllib.request.urlopen(u,timeout=20))
    if r["status"]!="success": return "ERR "+str(r.get("error"))[:60]
    return [(x["metric"],x["value"][1]) for x in r["data"]["result"]]
print("target总数/掉线:",q("count(up)"),q("sum(up==0)"))
for m in ["traces_service_graph_request_total","node_processes_pids","node_systemd_units","node_interrupts_total","kube_endpoint_info","kube_ingress_info","kube_secret_info","kube_horizontalpodautoscaler_status_current_replicas"]:
    print(f"  {m:58} {q('count('+m+')')}")
print("服务图边:",q("sum by (client,server) (traces_service_graph_request_total)"))
