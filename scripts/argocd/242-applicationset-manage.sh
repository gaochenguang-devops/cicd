#!/usr/bin/env bash
# =============================================================================
# ApplicationSet 管理脚本（绕开 Web UI 的只读限制）
#
# 【为什么需要这个脚本】
#   ArgoCD 的 ApplicationSets 界面从 v3.5.0 引入，到 v3.6.3 仍是 **alpha** 功能，
#   官方文档给出的能力范围只有四项：列表、资源树、状态栏/Conditions、侧滑面板
#   （Summary / Manifest / Events / Preview）。
#   自始至终没有 Delete / Edit / Create —— UI 只做了「看」，没做「改」。
#   所以 Web 上找不到删除按钮不是权限问题，也不是版本问题，是功能没实现。
#   官方给出的管理途径是 CLI 或 kubectl，就是本脚本。
#
#   顺带一提：即便哪天 UI 加了按钮，本项目的 argocd-rbac-cm 里三个自定义角色
#   （role:dev / role:sre / role:prod-release）都没有 applicationsets 授权，
#   请求仍会落到 policy.default = role:readonly 上被拒。
#
# 【删除的级联后果，动手前必须知道】
#   删除 ApplicationSet 会连带删除它生成的所有 Application（默认级联），
#   而每个 Application 被删时又会删掉它管理的集群资源（除非开了
#   preserveResourcesOnDeletion）。也就是说删一个 appset 可能一次性清掉
#   多个命名空间里的 Deployment/Service/Rollout。
#   本脚本的 delete 子命令默认先做影响预演，必须显式加 --yes 才真删。
#
# 用法：
#   ./242-applicationset-manage.sh list
#   ./242-applicationset-manage.sh show demo-auto
#   ./242-applicationset-manage.sh children demo-auto     # 它生成了哪些 Application
#   ./242-applicationset-manage.sh impact demo-auto       # 删除会影响什么（只读）
#   ./242-applicationset-manage.sh preserve demo-auto     # 加 preserveResourcesOnDeletion
#   ./242-applicationset-manage.sh delete demo-auto       # 预演，不真删
#   ./242-applicationset-manage.sh delete demo-auto --yes # 真删
#   ./242-applicationset-manage.sh disable demo-auto      # 暂停生成（不删任何东西）
# =============================================================================
set -euo pipefail

NS="${ARGO_NS:-argocd}"
CMD="${1:-list}"
NAME="${2:-}"
CONFIRM="${3:-}"

C_G=$'\033[32m'; C_Y=$'\033[33m'; C_R=$'\033[31m'; C_B=$'\033[36m'; C_0=$'\033[0m'
ok()   { echo "${C_G}  OK  ${C_0} $*"; }
warn() { echo "${C_Y}  !!  ${C_0} $*"; }
die()  { echo "${C_R} FAIL ${C_0} $*" >&2; exit 1; }
sec()  { echo; echo "${C_B}== $* ==${C_0}"; }

# 有些版本给生成的 Application 打 label，有些只写 ownerReferences。
# 本环境实测：label 不存在，只有 ownerReferences ——所以统一走 ownerReferences，
# 否则会得到空列表，让人误判「删这个 appset 没影响」。
children_of() {
  local appset="$1"
  kubectl -n "$NS" get application -o json 2>/dev/null | python3 -c "
import sys,json
name=sys.argv[1]
d=json.load(sys.stdin)
out=[]
for i in d.get('items',[]):
    for o in (i['metadata'].get('ownerReferences') or []):
        if o.get('name')==name and 'ApplicationSet' in (o.get('kind') or ''):
            s=i.get('spec',{})
            out.append((i['metadata']['name'],
                        s.get('project',''),
                        (s.get('destination') or {}).get('namespace','')))
for n,p,ns in sorted(out):
    print('%s\t%s\t%s' % (n,p,ns))
" "$appset"
}

cmd_list() {
  sec "ApplicationSet 列表（namespace: $NS）"
  kubectl -n "$NS" get applicationset -o json 2>/dev/null | python3 -c '
import sys,json
d=json.load(sys.stdin)
rows=[]
for i in d.get("items",[]):
    n=i["metadata"]["name"]
    gens=i.get("spec",{}).get("generators") or []
    def gtype(g):
        for k in ("matrix","merge","git","list","clusters","scmProvider","pullRequest","clusterDecisionResource","plugin"):
            if k in g: return k
        return "?"
    t="+".join(sorted({gtype(g) for g in gens})) or "-"
    kids=[j["metadata"]["name"] for j in d.get("items",[])]  # 占位
    rows.append((n,t))
w=max([len(r[0]) for r in rows]+[4])
print("  %-*s  %s" % (w,"NAME","GENERATOR"))
for n,t in rows: print("  %-*s  %s" % (w,n,t))
'
  echo
  echo "  提示：Web UI 只读（alpha 功能），增删改只能走本脚本或 argocd appset"
}

cmd_show() {
  [ -n "$NAME" ] || die "用法: $0 show <name>"
  sec "$NAME 的概要"
  kubectl -n "$NS" get applicationset "$NAME" -o json | python3 -c '
import sys,json
d=json.load(sys.stdin)
m=d["metadata"]; s=d.get("spec",{})
print("  名称      :", m["name"])
print("  创建时间  :", m.get("creationTimestamp"))
print("  project   :", (s.get("template",{}).get("spec",{}) or {}).get("project"))
tg=(s.get("template",{}).get("spec",{}) or {}).get("destination",{}) or {}
print("  目标集群  :", tg.get("server") or tg.get("name"))
print("  目标ns    :", tg.get("namespace"))
print("  生成器数  :", len(s.get("generators") or []))
sp=(s.get("syncPolicy") or {})
print("  preserveResourcesOnDeletion:", sp.get("preserveResourcesOnDeletion", False))
print("  --- 生成器类型 ---")
def walk(g, depth=0):
    for k in ("matrix","merge"):
        if k in g:
            for sub in (g[k].get("generators") or []):
                walk(sub, depth+1)
            return
    for k in ("git","list","clusters","scmProvider","pullRequest","clusterDecisionResource","plugin"):
        if k in g:
            print("   ", "  "*depth + "-", k, ":", json.dumps(g[k], ensure_ascii=False)[:160])
            return
for g in (s.get("generators") or []):
    walk(g)
cond=(d.get("status",{}).get("conditions") or [])
if cond:
    print("  --- 条件 ---")
    for c in cond: print("   ", c.get("type"), "=", c.get("status"), "|", (c.get("message") or "")[:70])
'
}

cmd_children() {
  [ -n "$NAME" ] || die "用法: $0 children <name>"
  sec "$NAME 生成的 Application"
  local rows; rows=$(children_of "$NAME")
  if [ -z "$rows" ]; then
    warn "这个 ApplicationSet 没有生成任何 Application（generator 可能没匹配到东西）"
    kubectl -n "$NS" get applicationset "$NAME" \
      -o jsonpath='{range .status.conditions[*]}  {.type}={.status} {.message}{"\n"}{end}' | sed 's/^/  /'
    return 0
  fi
  printf "  %-20s %-16s %s\n" NAME PROJECT DEST_NS
  echo "$rows" | while IFS=$'\t' read -r n p ns; do
    printf "  %-20s %-16s %s\n" "$n" "$p" "$ns"
  done
}

cmd_impact() {
  [ -n "$NAME" ] || die "用法: $0 impact <name>"
  sec "删除 $NAME 的影响面（只读预演）"
  local preserve
  preserve=$(kubectl -n "$NS" get applicationset "$NAME" \
    -o jsonpath='{.spec.syncPolicy.preserveResourcesOnDeletion}' 2>/dev/null || echo "")
  echo "  preserveResourcesOnDeletion: ${preserve:-<未设置，默认 false>}"
  echo

  local rows; rows=$(children_of "$NAME")
  echo "  --- 会被连带删除的 Application ---"
  if [ -z "$rows" ]; then
    echo "    (无)"
  else
    printf "    %-20s %-16s %s\n" NAME PROJECT DEST_NS
    echo "$rows" | while IFS=$'\t' read -r n p ns; do
      printf "    %-20s %-16s %s\n" "$n" "$p" "$ns"
    done
  fi
  echo

  echo "  --- 这些 Application 当前管理的集群资源 ---"
  if [ -z "$rows" ]; then
    echo "    (无)"
  else
    while IFS=$'\t' read -r n _ _; do
      echo "    [$n]"
      kubectl -n "$NS" get application "$n" -o json 2>/dev/null | python3 -c '
import sys,json
d=json.load(sys.stdin)
res=(d.get("status",{}).get("resources") or [])
for r in res:
    print("      %-14s %-38s %s" % (r.get("kind"), r.get("name"), r.get("namespace") or "-"))
if not res: print("      (无已跟踪资源)")
'
    done <<< "$rows"
  fi
  echo
  if [ "$preserve" = "true" ]; then
    ok "已开 preserveResourcesOnDeletion：删 appset 只删 Application，集群里的资源会保留"
  else
    warn "未开 preserveResourcesOnDeletion：删 appset → 连锁删 Application → 再连锁删集群资源"
    echo "  要保住业务，先执行： $0 preserve $NAME"
  fi
}

cmd_preserve() {
  [ -n "$NAME" ] || die "用法: $0 preserve <name>"
  sec "给 $NAME 打开 preserveResourcesOnDeletion"
  kubectl -n "$NS" patch applicationset "$NAME" --type merge \
    -p '{"spec":{"syncPolicy":{"preserveResourcesOnDeletion":true}}}' | sed 's/^/  /'
  ok "已设置；此后删除 appset 不会连带删除集群资源"
}

cmd_disable() {
  [ -n "$NAME" ] || die "用法: $0 disable <name>"
  sec "暂停 $NAME 生成（保留已有 Application 与资源）"
  kubectl -n "$NS" patch applicationset "$NAME" --type merge \
    -p '{"metadata":{"annotations":{"argocd.argoproj.io/skip-reconcile":"true"}}}' | sed 's/^/  /'
  warn "这只是停止调谐；要彻底停用可加 spec.template.spec.syncPolicy 或删掉 generators"
  echo "  恢复： kubectl -n $NS annotate applicationset $NAME argocd.argoproj.io/skip-reconcile-"
}

cmd_delete() {
  [ -n "$NAME" ] || die "用法: $0 delete <name> [--yes]"
  cmd_impact "$NAME"
  echo
  if [ "$CONFIRM" != "--yes" ]; then
    warn "这是预演。要真删，请重跑并加 --yes"
    echo "  $0 delete $NAME --yes"
    return 0
  fi
  sec "执行删除"
  # 先删子 Application 再删 appset，避免 generator 在删除过程中又重建
  local rows; rows=$(children_of "$NAME")
  if [ -n "$rows" ]; then
    while IFS=$'\t' read -r app _ _; do
      echo "  删除 Application: $app"
      kubectl -n "$NS" delete application "$app" --wait=false 2>&1 | sed 's/^/    /' || true
    done <<< "$rows"
  fi
  echo "  删除 ApplicationSet: $NAME"
  kubectl -n "$NS" delete applicationset "$NAME" 2>&1 | sed 's/^/    /'
  ok "完成"
  echo
  echo "  若之前没有 preserveResourcesOnDeletion，集群资源已被级联删除。"
  echo "  核对： kubectl -n dev-app get all"
}

case "$CMD" in
  list)     cmd_list ;;
  show)     cmd_show ;;
  children) cmd_children ;;
  impact)   cmd_impact ;;
  preserve) cmd_preserve ;;
  disable)  cmd_disable ;;
  delete)   cmd_delete ;;
  *) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//' ;;
esac