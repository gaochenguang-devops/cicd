import json,urllib.request,urllib.parse
def q(e):
    u="http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query?"+urllib.parse.urlencode({"query":e})
    return json.load(urllib.request.urlopen(u,timeout=20))["data"]["result"]
print("reporter分布:", [(r["metric"].get("reporter"),r["value"][1]) for r in q("sum by (reporter) (istio_requests_total)")])
print("destination 5xx:", q('sum by (destination_workload) (rate(istio_requests_total{reporter="destination",response_code=~"5.."}[5m]))')[:3])
print("servicegraph指标:", [m for m in ["traces_service_graph_request_total","traces_service_graph_request_failed_total"] if q("count("+m+")")])
print("jvm指标:", [m for m in ["jvm_memory_used_bytes","jvm_gc_collection_seconds_count"] if q("count("+m+")")])
print("进程/系统类:", [(m,len(q("count("+m+")"))) for m in ["node_processes_pids","node_systemd_units","node_tcp_connection_states","node_pressure_cpu_waiting_seconds_total","node_cpu_core_throttles_total"]])
print("kube_endpoint_info:", len(q("count(kube_endpoint_info)")), "kube_statefulset_labels:",len(q("count(kube_statefulset_labels)")),"kube_hpa_labels:",len(q("count(kube_hpa_labels)")))
