#!/usr/bin/env bash
set -euo pipefail

# Lab 3 Experiment C: API replica scaling (2 -> 1 -> 2) under continuous load
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAMESPACE="${NAMESPACE:-venue-booking}"
PROM_URL="${PROM_URL:-http://127.0.0.1:19090}"
FRONTEND_URL="${FRONTEND_URL:-http://127.0.0.1:30080}"
LOAD_DURATION="${LOAD_DURATION:-400}"
INTERVAL="${INTERVAL:-0.25}"
OUT="${OUT:-/tmp/lab3-experiment-c-evidence.txt}"

ts_both() {
  TZ=Asia/Shanghai date '+%Y-%m-%d %H:%M:%S CST'
}

ts_utc() {
  date -u '+%Y-%m-%dT%H:%M:%SZ'
}

ts_epoch() {
  date '+%s'
}

kubectl -n "${NAMESPACE}" delete pod lab3-exp-c --ignore-not-found --wait=true >/dev/null 2>&1 || true

# 确保实验前 API 为 2 副本且就绪
kubectl -n "${NAMESPACE}" scale deployment/api --replicas=2 >/dev/null
kubectl -n "${NAMESPACE}" rollout status deployment/api --timeout=120s

{
  echo "# Lab 3 Experiment C Evidence (API Scaling 2 -> 1 -> 2)"
  echo "started_at=$(ts_both) ($(ts_utc))"
  echo ""
  echo "## 0. 实验前基线状态 (replicas=2)"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee "${OUT}"

echo "[exp-c] 启动集群内负载 Pod (python:3.12-slim)..."
kubectl -n "${NAMESPACE}" run lab3-exp-c --restart=Never --image=python:3.12-slim --image-pull-policy=IfNotPresent --command -- sleep 900 >/dev/null
kubectl -n "${NAMESPACE}" wait --for=condition=Ready pod/lab3-exp-c --timeout=120s

# 在后台启动持续负载脚本
LOAD_LOG="/tmp/lab3-exp-c-load.log"
rm -f "${LOAD_LOG}"
kubectl -n "${NAMESPACE}" exec -i lab3-exp-c -- python3 - \
  --url http://api:8080 --duration "${LOAD_DURATION}" --interval "${INTERVAL}" \
  < "${ROOT_DIR}/scripts/load-test.py" > "${LOAD_LOG}" 2>&1 &
LOAD_PID=$!

cleanup() {
  if kill -0 "${LOAD_PID}" 2>/dev/null; then
    kill "${LOAD_PID}" 2>/dev/null || true
  fi
  kubectl -n "${NAMESPACE}" delete pod lab3-exp-c --ignore-not-found --wait=false >/dev/null 2>&1 || true
  # 恢复 2 副本
  kubectl -n "${NAMESPACE}" scale deployment/api --replicas=2 >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 等待负载脚本输出 start 事件
until grep -q '"event": "start"' "${LOAD_LOG}" 2>/dev/null; do
  sleep 1
done

T_START_EPOCH=$(ts_epoch)
{
  echo ""
  echo "T0_LOAD_START=$(ts_both) ($(ts_utc)) epoch=${T_START_EPOCH}"
  cat "${LOAD_LOG}"
} | tee -a "${OUT}"

echo "[exp-c] Phase 1: 维持 replicas=2 基线负载 105 秒..."
sleep 105

{
  echo ""
  echo "## 1. 基线末尾状态 (T0+105s, replicas=2)"
  echo "time=$(ts_both) ($(ts_utc))"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee -a "${OUT}"

echo "[exp-c] Phase 2: 执行缩容 2 -> 1..."
T1_REQ=$(ts_both)
T1_UTC=$(ts_utc)
kubectl -n "${NAMESPACE}" scale deployment/api --replicas=1
kubectl -n "${NAMESPACE}" rollout status deployment/api --timeout=90s
T1_DONE=$(ts_both)
T1_DONE_UTC=$(ts_utc)

{
  echo ""
  echo "## 2. 缩容操作 (2 -> 1)"
  echo "T1_SCALE_DOWN_CMD=${T1_REQ} (${T1_UTC})"
  echo "T1_SCALE_DOWN_READY=${T1_DONE} (${T1_DONE_UTC})"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee -a "${OUT}"

echo "[exp-c] 维持 replicas=1 负载 135 秒..."
sleep 135

{
  echo ""
  echo "## 3. 单副本运行末尾状态 (replicas=1)"
  echo "time=$(ts_both) ($(ts_utc))"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee -a "${OUT}"

echo "[exp-c] Phase 3: 执行扩容 1 -> 2..."
T2_REQ=$(ts_both)
T2_UTC=$(ts_utc)
kubectl -n "${NAMESPACE}" scale deployment/api --replicas=2
kubectl -n "${NAMESPACE}" rollout status deployment/api --timeout=120s
T2_DONE=$(ts_both)
T2_DONE_UTC=$(ts_utc)

{
  echo ""
  echo "## 4. 扩容操作 (1 -> 2)"
  echo "T2_SCALE_UP_CMD=${T2_REQ} (${T2_UTC})"
  echo "T2_SCALE_UP_READY=${T2_DONE} (${T2_DONE_UTC})"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee -a "${OUT}"

echo "[exp-c] 等待负载脚本完成..."
wait "${LOAD_PID}"
LOAD_EXIT=$?
T3_END=$(ts_both)
T3_UTC=$(ts_utc)
T3_EPOCH=$(ts_epoch)

{
  echo ""
  echo "## 5. 负载结束统计"
  echo "T3_LOAD_END=${T3_END} (${T3_UTC}) epoch=${T3_EPOCH} exit=${LOAD_EXIT}"
  cat "${LOAD_LOG}"
} | tee -a "${OUT}"

echo "[exp-c] 等待 45 秒冷却采样..."
sleep 45
T4_END=$(ts_both)
T4_UTC=$(ts_utc)
T4_EPOCH=$(ts_epoch)

echo "[exp-c] 验证实验后业务接口与前端代理完全正常..."
SMOKE_OUT=$(NO_PROXY="127.0.0.1,localhost" no_proxy="127.0.0.1,localhost" python3 "${ROOT_DIR}/backend/scripts/smoke.py" --url "${FRONTEND_URL}" --via-frontend)

{
  echo ""
  echo "## 6. 实验后冷却与业务复验"
  echo "T4_COOLDOWN_END=${T4_END} (${T4_UTC}) epoch=${T4_EPOCH}"
  echo "smoke_via_frontend=${SMOKE_OUT}"
  kubectl -n "${NAMESPACE}" get deployment,pods -l app=api -o wide
} | tee -a "${OUT}"

# 查询 Prometheus 区间数据
kubectl port-forward -n monitoring svc/kps-kube-prometheus-stack-prometheus 19090:9090 >/tmp/prom_exp_c_pf.log 2>&1 &
PF_PROM=$!
sleep 3

RANGE_START=$((T_START_EPOCH - 60))
RANGE_END="${T4_EPOCH}"

python3 - "${PROM_URL}" "${RANGE_START}" "${RANGE_END}" >> "${OUT}" <<'PY'
import json, sys, urllib.parse, urllib.request
from datetime import datetime, timezone, timedelta

prom_url, start_s, end_s = sys.argv[1], sys.argv[2], sys.argv[3]
tz_cst = timezone(timedelta(hours=8))

queries = [
    ("desired_replicas", 'kube_deployment_spec_replicas{namespace="venue-booking",deployment="api"}'),
    ("available_replicas", 'kube_deployment_status_replicas_available{namespace="venue-booking",deployment="api"}'),
    ("up_targets", 'sum(up{namespace="venue-booking",service="api"})'),
    ("api_rps_by_pod", 'sum by (pod) (rate(http_server_requests_seconds_count{namespace="venue-booking",uri!~"/actuator/.*"}[2m]))'),
    ("api_cpu_by_pod", 'sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="venue-booking",container="api"}[2m]))'),
    ("api_mem_mib_by_pod", 'sum by (pod) (container_memory_working_set_bytes{namespace="venue-booking",container="api"}) / 1024 / 1024'),
]

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
print("\n## 7. Prometheus 区间采样数据 (step=15s)")
for name, expr in queries:
    qs = urllib.parse.urlencode({"query": expr, "start": start_s, "end": end_s, "step": "15"})
    with opener.open(f"{prom_url}/api/v1/query_range?{qs}", timeout=10) as resp:
        data = json.load(resp)["data"]["result"]
    print(f"\n### {name}: `{expr}`")
    for series in data:
        metric = series["metric"]
        label_str = ",".join(f"{k}={v}" for k, v in sorted(metric.items())) or "total"
        vals = []
        for ts, val in series["values"]:
            t_str = datetime.fromtimestamp(float(ts), tz_cst).strftime("%H:%M:%S")
            vals.append(f"{t_str}={float(val):.3f}")
        print(f"- {{{label_str}}}: " + " ".join(vals))
PY

kill "${PF_PROM}" 2>/dev/null || true
echo "[exp-c] 完成，证据已写入 ${OUT}"
