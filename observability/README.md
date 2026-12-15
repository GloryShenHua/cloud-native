# Lab 3 可观测性配置与 Dashboard 说明

本目录包含 Lab 3 监控基础设施 Helm 配置与 Grafana Dashboard：

## 目录结构

```text
observability/
├── kube-prometheus-stack-values.yaml          # Helm 安装配置（适配本地 K3s 与自动发现 ServiceMonitor）
├── dashboards/
│   └── venue-booking-lab3-dashboard.json      # 小组 6 类 11 面板 Grafana Dashboard
└── README.md                                  # 本说明文档
```

## 1. 部署监控栈（`monitoring` 命名空间）

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install kps prometheus-community/kube-prometheus-stack \
  --version 96.2.1 --namespace monitoring --create-namespace \
  -f observability/kube-prometheus-stack-values.yaml --wait
```

部署完成后应用业务 API 的 `ServiceMonitor`：

```bash
kubectl apply -f k8s/21-api-servicemonitor.yaml
```

本地通过端口转发访问 Prometheus 与 Grafana：

```bash
kubectl port-forward -n monitoring svc/kps-kube-prometheus-stack-prometheus 9090:9090
kubectl port-forward -n monitoring svc/kps-grafana 3000:80
```

Grafana 管理员默认账号为 `admin`，随机密码存储在 `monitoring` 命名空间的 `kps-grafana` Secret（`admin-password` 字段）中，仅供本地登录使用。

本地配置关闭 Chart 自带 Dashboard 和默认插件预装，开启 Grafana 的 SQLite WAL，并为 Grafana 留出 1 核 CPU 的上限。复验中 Grafana 自身 `/metrics` 多次超时，因此关闭其自监控采集。业务 API、kubelet 和 kube-state-metrics 指标由 Prometheus 采集。安装或升级后按下面步骤导入小组 Dashboard。 [Grafana 插件预装配置](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#preinstall_disabled) · [Grafana SQLite WAL 配置](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#wal)

## 2. Dashboard 导入

1. 登录 Grafana（`http://localhost:3000`）→ Dashboards → New → Import。
2. 上传 `observability/dashboards/venue-booking-lab3-dashboard.json`。
3. 导入后在页面顶部的 `Prometheus 数据源` 下拉框选择本组的数据源（默认 UID 为 `prometheus`）。
4. 保存后即可按实验时间范围查看六类面板；面板同时兼容 containerd CRI 与 Colima/Docker cgroupfs 的 cAdvisor 指标格式。

## 3. 指标依赖与实验脚本

| 面板类别 | 数据来源与关键指标 |
|---|---|
| API 请求速率、错误比例、响应时间 | Spring Boot Actuator + Micrometer Prometheus（`/actuator/prometheus`，`http_server_requests_seconds_*`） |
| Pod CPU / 内存资源使用 | kubelet / cAdvisor（`container_cpu_usage_seconds_total`、`container_memory_working_set_bytes`） |
| 工作负载状态与后台任务 | kube-state-metrics（`kube_deployment_*`、`kube_statefulset_*`、`kube_pod_container_status_restarts_total`、`kube_job_*`、`kube_cronjob_*`、`kube_daemonset_*`） |

关联文档与自动化脚本：
- 实验 A（正常业务负载）：`scripts/load-test.py`、[docs/lab3-experiment-a.md](../docs/lab3-experiment-a.md)
- 实验 B（工作负载观测）：`scripts/lab3-experiment-b.sh`、[docs/lab3-liuhexin-section.md](../docs/lab3-liuhexin-section.md)
- 实验 C（API 扩缩容 `2 → 1 → 2`）：`scripts/lab3-experiment-c.sh`
- 完整汇总报告：[docs/lab3-report.md](../docs/lab3-report.md)

## 4. 实验 B 触发与采证

从仓库根目录用 Bash 执行。确认当前上下文是本组的本地实验集群，Prometheus 已转发到 `127.0.0.1:9090`，Lab 2 的 `venue-usage-report-sql` ConfigMap 已部署。手动 Job 使用现有 Lab 2 脚本创建，随后临时将定时任务设为每分钟，等控制器生成一个新 Job 并完成。采证后退出子 shell 时会恢复原计划。

```bash
(
  set -euo pipefail
  lab3_report_date=$(TZ=Asia/Shanghai date +%F)
  lab3_manual_job="lab3-b-manual-$(date +%s)"
  lab3_cronjob=venue-usage-report-cron
  lab3_kube() { kubectl -n venue-booking "$@"; }

  ./k8s/scripts/run-venue-usage-report.sh "$lab3_manual_job" "$lab3_report_date" "$lab3_report_date"
  lab3_kube wait --for=condition=Complete "job/$lab3_manual_job" --timeout=120s

  lab3_schedule=$(lab3_kube get cronjob "$lab3_cronjob" -o jsonpath='{.spec.schedule}')
  lab3_previous=$(lab3_kube get cronjob "$lab3_cronjob" -o jsonpath='{.status.lastScheduleTime}')
  lab3_restore_schedule() {
    lab3_kube patch cronjob "$lab3_cronjob" --type=merge \
      -p "$(printf '{"spec":{"schedule":"%s"}}' "$lab3_schedule")"
  }
  trap lab3_restore_schedule EXIT
  lab3_kube patch cronjob "$lab3_cronjob" --type=merge -p '{"spec":{"schedule":"* * * * *"}}'
  for lab3_attempt in {1..24}; do
    lab3_latest=$(lab3_kube get cronjob "$lab3_cronjob" -o jsonpath='{.status.lastScheduleTime}')
    if [[ -n "$lab3_latest" && "$lab3_latest" != "$lab3_previous" ]]; then break; fi
    sleep 5
  done
  if [[ -z "$lab3_latest" || "$lab3_latest" == "$lab3_previous" ]]; then
    echo '等待新的 CronJob 调度超时。' >&2
    exit 1
  fi
  lab3_auto_job=$(lab3_kube get jobs \
    -o 'jsonpath={range .items[?(@.metadata.ownerReferences[0].name=="venue-usage-report-cron")]}{.metadata.creationTimestamp}{" "}{.metadata.name}{"\n"}{end}' \
    | sort | tail -1 | awk '{print $2}')
  lab3_kube wait --for=condition=Complete "job/$lab3_auto_job" --timeout=120s
  sleep 30
  PROM_URL=http://127.0.0.1:9090 ./scripts/lab3-experiment-b.sh
)
```

在 Grafana 对照 Job 完成条件、CronJob 所有者和最近调度时间。手动 Job 与定时 Job 均计入成功总数，定时成功数只计算由 `venue-usage-report-cron` 创建的 Job。采证脚本默认写入 `docs/lab3-experiment-b-<时间>.txt`，也可以用 `OUT` 指定路径。
