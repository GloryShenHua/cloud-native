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
helm install kps prometheus-community/kube-prometheus-stack \
  --namespace monitoring --create-namespace \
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

## 2. Dashboard 导入

1. 登录 Grafana（`http://localhost:3000`）→ Dashboards → New → Import。
2. 上传 `observability/dashboards/venue-booking-lab3-dashboard.json`。
3. 在 `Prometheus 数据源` 下拉框中选择本组的 Prometheus 数据源（默认 UID 为 `prometheus`）。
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
