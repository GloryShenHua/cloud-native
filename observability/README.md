# Lab 3 可观测性（刘和鑫部分）

本目录包含 Lab 3 中 **Grafana Dashboard + 实验 B（Kubernetes 工作负载观测）** 的交付物。

## 文件

```text
observability/
├── dashboards/
│   └── venue-booking-lab3-dashboard.json   # 可直接导入 Grafana 的 Dashboard
└── README.md
docs/
├── lab3-liuhexin-section.md                # 报告章节（可直接并入小组总报告）
└── screenshots/lab3/                       # Dashboard 和实验 B 截图
scripts/
└── lab3-experiment-b.sh                    # 采集实验 B 证据的脚本
```

## Dashboard 导入

1. Grafana → Dashboards → New → Import。
2. 上传 `observability/dashboards/venue-booking-lab3-dashboard.json`。
3. 在 `Prometheus 数据源` 下拉框中选择本组的 Prometheus 数据源；如果数据源 UID 是 `prometheus`，会自动选中。
4. 保存后默认查看最近 30 分钟，可手动改成实验时间范围。

Dashboard 使用标准指标名，不依赖某个特定的 Helm release 名称；正式环境使用施钧凯部署的 Prometheus / Grafana 即可。

## 指标依赖

| 面板 | 依赖 |
|---|---|
| API 请求速率、错误比例、响应时间 | 徐润杰接入的 Micrometer Prometheus 指标，路径 `/actuator/prometheus`，指标名 `http_server_requests_seconds_*` |
| CPU / 内存 | kube-prometheus-stack 或 cAdvisor 提供的 `container_cpu_usage_seconds_total`、`container_memory_working_set_bytes` |
| Deployment / StatefulSet / Job / CronJob / DaemonSet / Pod 重启 / 节点数 | kube-state-metrics 的 `kube_*` 指标 |

如果 API 面板显示 `No data`，先确认：

```bash
kubectl -n venue-booking get pods -l app=api
kubectl -n venue-booking port-forward svc/api 8080:8080
curl http://127.0.0.1:8080/actuator/prometheus | head
```

并确认 Prometheus 的 Targets 页面里 `kubernetes-pods` 下有 2 个 API 抓取目标且状态为 `UP`。

## 实验 B 采集脚本

```bash
chmod +x scripts/lab3-experiment-b.sh
PROM_URL=http://127.0.0.1:9090 ./scripts/lab3-experiment-b.sh
```

脚本只读取集群和 Prometheus，不修改任何资源；会生成一份包含 `kubectl get` 和 PromQL 原始结果的文本文件。手动触发 Job、临时把 CronJob 改成每分钟执行等操作见 `docs/lab3-liuhexin-section.md` 的 4.3 节。

## 说明

- Dashboard 只消费 Prometheus，不负责安装 Prometheus / Grafana；监控组件由施钧凯负责。
- 业务 API 指标由徐润杰负责接入；本部分只定义 Dashboard 查询和实验 B。
- 本地验证环境是单节点 Docker Desktop Kubernetes，DaemonSet 显示 `1/1`；双节点环境会自动显示 `2/2`，查询不需要改。
