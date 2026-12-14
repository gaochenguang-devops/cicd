import json,urllib.request,urllib.parse
def q(e):
    u="http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query?"+urllib.parse.urlencode({"query":e})
    r=json.load(urllib.request.urlopen(u,timeout=20))
    return len(r["data"]["result"])
for m in ["kube_statefulset_created","kube_daemonset_created","kube_secret_info","kube_networkpolicy_created",
          "kube_ingress_created","kube_hpa_created","kube_endpoint_address_available","kube_endpoint_address_not_ready",
          "kube_service_info","kube_pod_info"]:
    print(f"{m:38} {q('count('+m+')')}")
