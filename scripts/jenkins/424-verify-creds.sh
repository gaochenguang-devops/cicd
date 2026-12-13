#!/bin/bash
# 逐个验证凭据可用性：只输出 HTTP 状态与身份字段，不打印口令
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
PW_JENKINS=$(cat /root/.ci/jenkins_pass)
PW_HARBOR=$(sed -n 2p /root/.ci/harbor_admin)
PAT=$(cat /root/.ci/pat)
SONAR_TOK=__SONAR_CI_TOKEN__
KC_PW=$(kubectl -n keycloak get secret keycloak-admin -o jsonpath='{.data.password}' | base64 -d)
OP_TOK=__OPENPROJECT_API_TOKEN__

p() { printf "%-24s %s\n" "$1" "$2"; }

p "gitlab_PAT" "$(curl -s -o /tmp/o -w '%{http_code}' -H "PRIVATE-TOKEN: $PAT" http://127.0.0.1/api/v4/user; echo -n ' '; grep -o '"username":"[^"]*"' /tmp/o | head -1)"
p "gitlab_root_pw" "$(curl -s -o /tmp/o -w '%{http_code}' -X POST http://127.0.0.1/oauth/token -d 'grant_type=password&username=root&password=__GITLAB_ROOT_PASS__' 2>/dev/null; echo -n ' '; grep -o '"error":"[^"]*"' /tmp/o | head -1)"
p "harbor_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -u "admin:$PW_HARBOR" http://127.0.0.1:30090/api/v2.0/projects?page_size=3; echo -n ' '; grep -o '"name":"[^"]*"' /tmp/o | head -1)"
p "harbor_robot_jenkins" "$(curl -s -o /tmp/o -w '%{http_code}' -u "$(sed -n 1p /root/.ci/harbor_robot):$(sed -n 2p /root/.ci/harbor_robot)" "http://127.0.0.1:30090/service/token?service=harbor-registry&scope=repository:apps/maven-demo:pull"; echo -n ' '; grep -o '"token":' /tmp/o | head -1)"
p "harbor_robot_scan" "$(curl -s -o /tmp/o -w '%{http_code}' -u "$(sed -n 1p /root/.ci/harbor_scan_robot):$(sed -n 2p /root/.ci/harbor_scan_robot)" "http://127.0.0.1:30090/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=1"; echo -n ' '; head -c 40 /tmp/o)"
p "sonar_token" "$(curl -s -o /tmp/o -w '%{http_code}' -u "$SONAR_TOK:" "https://sonar.corp.local/api/authentication/validate" -k; echo -n ' '; grep -o '"valid":[a-z]*' /tmp/o)"
p "sonar_admin_pw" "$(curl -s -o /tmp/o -w '%{http_code}' -u "sonaradmin:__SONAR_ADMIN_PASS__" "https://sonar.corp.local/api/authentication/validate" -k; echo -n ' '; grep -o '"valid":[a-z]*' /tmp/o)"
p "jenkins_breakglass" "$(curl -s -o /tmp/o -w '%{http_code}' -u "breakglass:$PW_JENKINS" http://127.0.0.1:30088/whoAmI/api/json; echo -n ' '; grep -o '"name":"[^"]*"' /tmp/o | head -1)"
p "grafana_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -u "admin:__GRAFANA_ADMIN_PASS__" -k https://grafana.corp.local/api/user; echo -n ' '; grep -o '"login":"[^"]*"' /tmp/o | head -1)"
p "argocd_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -k -X POST https://argocd.corp.local/api/v1/session -H 'Content-Type: application/json' -d '{"username":"admin","password":"__ARGOCD_ADMIN_PASS__"}'; echo -n ' '; grep -o '"error":"[^"]*"' /tmp/o | head -1)"
p "nexus_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -u 'admin:__NEXUS_ADMIN_PASS__' -k https://nexus.corp.local/service/rest/v1/status; echo -n ' '; head -c 30 /tmp/o)"
p "openproject_token" "$(curl -s -o /tmp/o -w '%{http_code}' -H "Authorization: Bearer $OP_TOK" -k https://openproject.corp.local/api/v3/users/me; echo -n ' '; grep -o '"login":"[^"]*"' /tmp/o | head -1)"
p "rancher_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -k -X POST https://rancher.corp.local/v3-public/localProviders/local?action=login -H 'Content-Type: application/json' -d '{"username":"admin","password":"__RANCHER_ADMIN_PASS__","responseType":"json"}'; echo -n ' '; grep -o '"type":"token"' /tmp/o | head -1)"
p "keycloak_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -k -X POST https://keycloak.corp.local/realms/master/protocol/openid-connect/token -d 'client_id=admin-cli' -d 'grant_type=password' -d 'username=admin' --data-urlencode "password=$KC_PW"; echo -n ' '; grep -o '"access_token"' /tmp/o | head -1)"
p "artifactory_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -u 'admin:__ARTIFACTORY_ADMIN_PASS__' -k https://artifactory.corp.local/artifactory/api/system/ping; echo -n ' '; head -c 20 /tmp/o)"
p "jaeger_ui" "$(curl -s -o /dev/null -w '%{http_code}' -k https://jaeger.corp.local/ ; echo)"
p "longhorn_ui" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: longhorn.corp.local' http://192.168.200.201/ ; echo)"
echo ""
echo "kc_password_len=${#KC_PW}"