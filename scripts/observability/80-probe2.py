import json,urllib.request,urllib.parse
def q(e):
    u="http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query?"+urllib.parse.urlencode({"query":e})
    try:
        r=json.load(urllib.request.urlopen(u,timeout=20))
        return len(r["data"]["result"]) if r["status"]=="success" else "ERR:"+str(r.get("error"))[:60]
    except Exception as ex: return "EX:"+str(ex)[:60]
print("jvm_memory{job=~\".*\"}:",q('jvm_memory_used_bytes{job=~".*"}'))
print("jvm job值:",[r["metric"].get("job") for r in json.load(urllib.request.urlopen("http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query?"+urllib.parse.urlencode({"query":"count by (job) (jvm_memory_used_bytes)"}),timeout=20))["data"]["result"]])
print("5xx app-red:",q('100 * sum by (destination_workload) (rate(istio_requests_total{reporter="destination",namespace=~".*",response_code=~"5.."}[5m])) / clamp_min(sum by (destination_workload) (rate(istio_requests_total{reporter="destination",namespace=~".*"}[5m])),0.001)'))
print("5xx 用dst_ns:",q('100 * sum by (destination_workload) (rate(istio_requests_total{reporter="destination",destination_workload_namespace=~".*",response_code=~"5.."}[5m]))'))
print("endpoint指标候选:",q("count(kube_endpoint_created)"),q("count(kube_endpoint_address_available)"))
print("KSM版本:",q('count(kube_endpoint_info)'))
g="http://grafana.monitoring.svc.cluster.local:3000/api/search?type=dash-db"
print("grafana看板数:",len(json.load(urllib.request.urlopen(g,timeout=20))))
