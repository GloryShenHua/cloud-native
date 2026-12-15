#!/usr/bin/env bash
set -euo pipefail

# Lab 3 Experiment B evidence collector (read-only; does not modify the cluster)
NAMESPACE="${NAMESPACE:-venue-booking}"
PROM_URL="${PROM_URL:-http://127.0.0.1:9090}"
OUT="${OUT:-docs/lab3-experiment-b-$(date +%Y%m%d-%H%M%S).txt}"

for cmd in kubectl curl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "缺少命令: $cmd" >&2
    exit 1
  fi
done

if ! curl --noproxy localhost,127.0.0.1 -fsS --max-time 5 "${PROM_URL}/-/ready" >/dev/null; then
  echo "Prometheus 未就绪。请先按 README 转发 monitoring 中的 Prometheus Service。" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"

{
  echo "# Lab 3 Experiment B evidence"
  echo "captured_at=$(date -Iseconds)"
  echo "namespace=${NAMESPACE}"
  echo "prometheus=${PROM_URL}"
  echo
  echo "## 1. 集群节点"
  kubectl get nodes -o wide
  echo
  echo "## 2. Deployment / StatefulSet / DaemonSet / Job / CronJob"
  kubectl -n "$NAMESPACE" get deployment,statefulset,daemonset,job,cronjob -o wide
  echo
  echo "## 3. Pod 状态"
  kubectl -n "$NAMESPACE" get pods -o wide
  echo
  echo "## 4. Job 与 CronJob 所有者"
  kubectl -n "$NAMESPACE" get jobs \
    -o 'custom-columns=JOB:.metadata.name,OWNER_KIND:.metadata.ownerReferences[0].kind,OWNER_NAME:.metadata.ownerReferences[0].name,CONDITION:.status.conditions[*].type'
} > "$OUT"

query() {
  local title="$1"
  local expr="${2//__NAMESPACE__/$NAMESPACE}"
  {
    echo
    echo "## ${title}"
    echo "promql: ${expr}"
    echo "result:"
  } >> "$OUT"
  if ! curl --noproxy localhost,127.0.0.1 -fsS -G --max-time 10 \
    --data-urlencode "query=${expr}" \
    "${PROM_URL}/api/v1/query" >> "$OUT" 2>> "$OUT"; then
    echo "Prometheus 查询失败（${title}），已采集的输出保存在 ${OUT}。" >&2
    return 1
  fi
  echo >> "$OUT"
}

query "Deployment 期望副本" 'kube_deployment_spec_replicas{namespace="__NAMESPACE__"}'
query "Deployment 可用副本" 'kube_deployment_status_replicas_available{namespace="__NAMESPACE__"}'
query "StatefulSet 期望副本" 'kube_statefulset_replicas{namespace="__NAMESPACE__"}'
query "StatefulSet 可用副本" 'kube_statefulset_status_replicas_available{namespace="__NAMESPACE__"} or kube_statefulset_status_replicas_ready{namespace="__NAMESPACE__"}'
query "StatefulSet 就绪副本" 'kube_statefulset_status_replicas_ready{namespace="__NAMESPACE__"}'
query "DaemonSet 期望 Pod 数" 'kube_daemonset_status_desired_number_scheduled{namespace="__NAMESPACE__"}'
query "DaemonSet 就绪 Pod 数" 'kube_daemonset_status_number_ready{namespace="__NAMESPACE__"}'
query "集群节点数" 'count(kube_node_info)'
query "Job 完成条件" 'kube_job_complete{namespace="__NAMESPACE__",condition="true"} == 1'
query "Job 失败条件" 'kube_job_failed{namespace="__NAMESPACE__",condition="true"} == 1'
query "Job 运行状态" 'kube_job_status_active{namespace="__NAMESPACE__"}'
query "CronJob 生成的 Job" 'kube_job_owner{namespace="__NAMESPACE__",owner_kind="CronJob"}'
query "CronJob 生成的成功 Job" '(kube_job_complete{namespace="__NAMESPACE__",condition="true"} == 1) and on(namespace,job_name) kube_job_owner{namespace="__NAMESPACE__",owner_kind="CronJob"}'
query "CronJob 生成的失败 Job" '(kube_job_failed{namespace="__NAMESPACE__",condition="true"} == 1) and on(namespace,job_name) kube_job_owner{namespace="__NAMESPACE__",owner_kind="CronJob"}'
query "CronJob 上次调度时间" 'kube_cronjob_status_last_schedule_time{namespace="__NAMESPACE__"}'
query "CronJob 活动数" 'kube_cronjob_status_active{namespace="__NAMESPACE__"}'
query "Pod 重启次数" 'sum by (pod) (kube_pod_container_status_restarts_total{namespace="__NAMESPACE__"})'

echo "evidence written to ${OUT}"
