#!/usr/bin/env bash
set -euo pipefail

# Lab 3 Experiment B evidence collector (read-only; does not modify the cluster)
NAMESPACE="${NAMESPACE:-venue-booking}"
PROM_URL="${PROM_URL:-http://127.0.0.1:9090}"
OUT="${OUT:-docs/lab3-experiment-b-$(date +%Y%m%d-%H%M%S).txt}"

mkdir -p "$(dirname "$OUT")"

for cmd in kubectl curl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "缺少命令: $cmd" >&2
    exit 1
  fi
done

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
} > "$OUT"

query() {
  local title="$1"
  local expr="$2"
  {
    echo
    echo "## ${title}"
    echo "promql: ${expr}"
    echo "result:"
  } >> "$OUT"
  if ! curl -fsS -G --max-time 10 \
    --data-urlencode "query=${expr}" \
    "${PROM_URL}/api/v1/query" >> "$OUT" 2>> "$OUT"; then
    echo "ERROR: Prometheus 查询失败，请确认已执行: kubectl port-forward -n monitoring svc/prometheus 9090:9090" >> "$OUT"
  fi
  echo >> "$OUT"
}

if curl -fsS --max-time 3 "${PROM_URL}/-/ready" >/dev/null 2>&1; then
  query "Deployment api 期望副本" 'kube_deployment_spec_replicas{namespace="venue-booking",deployment="api"}'
  query "Deployment api 可用副本" 'kube_deployment_status_replicas_available{namespace="venue-booking",deployment="api"}'
  query "Deployment frontend 期望副本" 'kube_deployment_spec_replicas{namespace="venue-booking",deployment="frontend"}'
  query "Deployment frontend 可用副本" 'kube_deployment_status_replicas_available{namespace="venue-booking",deployment="frontend"}'
  query "StatefulSet database 期望副本" 'kube_statefulset_replicas{namespace="venue-booking",statefulset="database"}'
  query "StatefulSet database 就绪副本" 'kube_statefulset_status_replicas_ready{namespace="venue-booking",statefulset="database"}'
  query "DaemonSet 期望 Pod 数" 'kube_daemonset_status_desired_number_scheduled{namespace="venue-booking"}'
  query "DaemonSet 就绪 Pod 数" 'kube_daemonset_status_number_ready{namespace="venue-booking"}'
  query "集群节点数" 'count(kube_node_info)'
  query "Job 成功数" 'sum(kube_job_status_succeeded{namespace="venue-booking"}) or vector(0)'
  query "Job 失败数" 'sum(kube_job_status_failed{namespace="venue-booking"}) or vector(0)'
  query "Job 运行中" 'sum(kube_job_status_active{namespace="venue-booking"}) or vector(0)'
  query "CronJob 上次调度时间" 'kube_cronjob_status_last_schedule_time{namespace="venue-booking"}'
  query "CronJob 活动数" 'kube_cronjob_status_active{namespace="venue-booking"}'
  query "Pod 重启次数" 'sum by (pod) (kube_pod_container_status_restarts_total{namespace="venue-booking"})'
else
  {
    echo
    echo "## Prometheus 不可达"
    echo "请先执行: kubectl port-forward -n monitoring svc/prometheus 9090:9090"
    echo "然后重新运行: PROM_URL=http://127.0.0.1:9090 $0"
  } >> "$OUT"
fi

echo "evidence written to ${OUT}"
