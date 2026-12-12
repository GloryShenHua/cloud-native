# Lab 3 可观测性实践：Grafana Dashboard 与实验 B

> 本文件是小组 Lab 3 报告中**刘和鑫负责部分**的初稿，可直接并入小组总报告。  
> 本部分只负责 Dashboard、PromQL 说明和实验 B（Kubernetes 工作负载观测）；业务 API 指标由徐润杰接入，Prometheus / Grafana 的正式部署由施钧凯负责。

## 1. 本部分范围与验证环境

本部分在本地单节点 Docker Desktop Kubernetes 上完成验证，使用的观测组件为：

| 组件 | 版本 / 说明 |
|---|---|
| Kubernetes | Docker Desktop Kubernetes `v1.36.1`，单节点 `desktop-control-plane` |
| Prometheus | `prom/prometheus:v2.54.1`，命名空间 `monitoring` |
| Grafana | `grafana/grafana:11.5.2`，命名空间 `monitoring` |
| kube-state-metrics | `v2.13.0`，命名空间 `monitoring` |
| 业务命名空间 | `venue-booking` |

Dashboard 使用标准指标名，正式环境替换为施钧凯部署的 Prometheus / Grafana 后，只需要重新选择 Prometheus 数据源即可导入使用。

## 2. Dashboard 总览

Dashboard 文件：[`observability/dashboards/venue-booking-lab3-dashboard.json`](../observability/dashboards/venue-booking-lab3-dashboard.json)

![图 4-1 Grafana Dashboard 总览，时间范围 2026-12-12 15:33–15:42](screenshots/lab3/dashboard-overview.png)

Dashboard 共 11 个面板，覆盖 Lab 3 要求的六类内容：

1. API 请求速率（按接口、状态码、Pod）
2. 4xx / 5xx 错误比例
3. API 响应时间（P95 与平均）
4. 本组命名空间各 Pod 的 CPU 和内存
5. Deployment / StatefulSet 的期望副本与可用副本
6. Pod 重启次数
7. Job 成功 / 失败 / 运行中
8. CronJob 上次调度时间
9. DaemonSet 期望数 / 就绪数 / 节点数

## 3. 面板与 PromQL

> 统一约定：业务 API 指标来自 Micrometer Prometheus Registry；Kubernetes 对象状态来自 kube-state-metrics；CPU / 内存来自 cAdvisor。`rate()` 的窗口使用 `5m`，因为 Prometheus 每 15 秒抓取一次，5 分钟窗口约包含 20 个样本，既能平滑抖动，也能在实验的几分钟尺度内看到变化。

### 3.1 API 请求、错误和响应时间

| 面板 | PromQL | 说明与观察结果 |
|---|---|---|
| API 请求速率（按接口和状态码） | `sum by (uri, status) (rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m])) > 0` | 按 `uri` 和 `status` 分组；过滤掉 Actuator 自身的健康检查，只看业务接口。实验中能看到 `/api/venues` 的 200、`/api/reservations` 的 201 和 409。 |
| API 总请求速率 | `sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m]))` | 用于看整体负载趋势。 |
| API 请求速率（按 Pod） | `sum by (pod) (rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m])) > 0` | 看两个 API 副本是否都分到请求；实验时两个 Pod 都有请求。 |
| 4xx / 5xx 错误比例 | `sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*", status=~"4..|5.."}[5m])) / clamp_min(sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m])), 1e-9)` | 分子是 4xx/5xx 请求速率，分母是总请求速率；`clamp_min` 防止除零。实验中故意制造的 409 冲突会把比例推高到约 25%。 |
| API 响应时间 P95 | `histogram_quantile(0.95, sum by (le, uri) (rate(http_server_requests_seconds_bucket{namespace="venue-booking", uri!~"/actuator/.*"}[5m]))) > 0` | 需要 Micrometer 暴露 Histogram 桶；没有 Histogram 时看下面的平均耗时。 |
| API 平均响应时间 | `sum(rate(http_server_requests_seconds_sum{namespace="venue-booking", uri!~"/actuator/.*"}[5m])) / clamp_min(sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m])), 1e-9)` | 总耗时除以请求数，作为 Histogram 不可用时的兜底。 |

![图 4-2 API 请求速率、错误比例和响应时间面板](screenshots/lab3/dashboard-api.png)

### 3.2 资源和 Kubernetes 工作负载

| 面板 | PromQL | 说明与观察结果 |
|---|---|---|
| Pod CPU | `sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="venue-booking", container!="", container!="POD"}[5m]))` | 来自 cAdvisor，单位是 cores；只统计业务容器。 |
| Pod 内存 | `sum by (pod) (container_memory_working_set_bytes{namespace="venue-booking", container!="", container!="POD"})` | 使用 working set，比 RSS 更接近实际内存压力。 |
| Deployment / StatefulSet 副本 | `kube_deployment_spec_replicas{namespace="venue-booking"}`、`kube_deployment_status_replicas_available{namespace="venue-booking"}`、`kube_statefulset_replicas{namespace="venue-booking"}`、`kube_statefulset_status_replicas_ready{namespace="venue-booking"}` | 期望副本看 spec，可用/就绪看 status；对应 Lab 2 的 frontend、api 和 database。 |
| Pod 重启次数 | `sum by (pod) (kube_pod_container_status_restarts_total{namespace="venue-booking"})` | 用于发现 CrashLoop；实验期间所有 Pod 重启次数为 0。 |
| Job 成功 / 失败 / 运行中 | `sum(kube_job_status_succeeded{namespace="venue-booking"}) or vector(0)` 等 | 手动 Job 和 CronJob 生成的 Job 都会计入；`or vector(0)` 保证没有失败 Job 时也显示 0。 |
| CronJob 上次调度时间 | `kube_cronjob_status_last_schedule_time{namespace="venue-booking"} * 1000` | kube-state-metrics 给的是 Unix 秒，Grafana 时间单位按毫秒显示，所以乘 1000。 |
| DaemonSet 期望 / 就绪 / 节点数 | `kube_daemonset_status_desired_number_scheduled{namespace="venue-booking"}`、`kube_daemonset_status_number_ready{namespace="venue-booking"}`、`count(kube_node_info)` | 期望 Pod 数应与符合条件的节点数一致；单节点环境中为 1/1。 |

![图 4-3 工作负载、Pod 重启、Job / CronJob / DaemonSet 面板](screenshots/lab3/dashboard-jobs.png)

## 4. 实验 B：Kubernetes 工作负载观测

### 4.1 实验目的

用 kube-state-metrics 的指标观察 Lab 2 中已有的 Deployment、StatefulSet、Job、CronJob 和 DaemonSet，并与 `kubectl get` 的输出逐项对照，确认 Dashboard 看到的状态和集群实际状态一致。

### 4.2 实验环境与时间

- 环境：Docker Desktop Kubernetes `v1.36.1`，单节点 `desktop-control-plane`
- 命名空间：`venue-booking`
- 实验时间：2026-12-12 15:31–15:42（Asia/Shanghai）
- Dashboard 时间范围：2026-12-12 15:33–15:42

### 4.3 操作步骤

1. 确认 Lab 2 工作负载正常运行：

```bash
kubectl -n venue-booking get deployment,statefulset,daemonset,job,cronjob -o wide
kubectl -n venue-booking get pods -o wide
```

2. 手动触发一次利用率报告 Job，并等待完成：

```bash
kubectl -n venue-booking create job \
  --from=cronjob/venue-usage-report-cron lab3-report-manual-standalone
kubectl -n venue-booking wait \
  --for=condition=complete job/lab3-report-manual-standalone --timeout=120s
kubectl -n venue-booking logs job/lab3-report-manual-standalone
```

3. 为了在几分钟内看到 CronJob 自动调度，临时把调度周期改为每分钟：

```bash
kubectl -n venue-booking patch cronjob venue-usage-report-cron \
  --type=merge -p '{"spec":{"schedule":"* * * * *"}}'
kubectl -n venue-booking get jobs
kubectl -n venue-booking get cronjob venue-usage-report-cron
```

观察到自动生成的 Job 后，恢复生产周期：

```bash
kubectl -n venue-booking patch cronjob venue-usage-report-cron \
  --type=merge -p '{"spec":{"schedule":"0 2 * * *"}}'
```

4. 在 Prometheus / Grafana 中查询对应指标，并与 `kubectl get` 的输出对照。

### 4.4 观测结果与对照

| 观测对象 | `kubectl get` 的实际输出 | Prometheus 指标 | 结论 |
|---|---|---|---|
| Deployment `api` | `2/2` READY，AVAILABLE `2` | `kube_deployment_spec_replicas=2`，`kube_deployment_status_replicas_available=2` | 一致 |
| Deployment `frontend` | `2/2` READY，AVAILABLE `2` | `kube_deployment_spec_replicas=2`，`kube_deployment_status_replicas_available=2` | 一致 |
| StatefulSet `database` | `1/1` READY | `kube_statefulset_replicas=1`，`kube_statefulset_status_replicas_ready=1` | 一致 |
| DaemonSet `node-api-healthcheck` | DESIRED `1`，READY `1` | `kube_daemonset_status_desired_number_scheduled=1`，`kube_daemonset_status_number_ready=1`；`count(kube_node_info)=1` | 一致；单节点环境中 1 个巡检 Pod 对应 1 个节点 |
| 手动 Job `lab3-report-manual-standalone` | `Complete`，COMPLETIONS `1/1` | `sum(kube_job_status_succeeded)=4`，`sum(kube_job_status_failed)=0`，`sum(kube_job_status_active)=0` | 手动 Job 和 3 个 CronJob 生成的 Job 都成功；当前没有失败或运行中的 Job |
| CronJob `venue-usage-report-cron` | SCHEDULE `0 2 * * *`，TIMEZONE `Asia/Shanghai`，LAST SCHEDULE `15:36`，ACTIVE `0` | `kube_cronjob_status_last_schedule_time` 换算为 `2026-12-12 15:36:00`，`kube_cronjob_status_active=0` | 一致；实验时临时改为每分钟，观察到自动生成的 Job 后已恢复 |
| Pod 重启次数 | 所有 Pod `RESTARTS=0` | `sum by (pod) (kube_pod_container_status_restarts_total)` 全部为 0 | 一致 |

补充记录：

- 15:31 第一次手动创建报告 Job 时，因为报告 SQL 的 ConfigMap `venue-usage-report-sql` 还没有创建，Pod 无法挂载卷，Job 最终进入失败状态；补上 ConfigMap 后重新执行，Job 在 3 秒内 `Complete`，日志中能看到 `INSERT 0 1` 和 `status=succeeded`。这说明 Job 的失败/成功状态可以通过 Kubernetes 和 KSM 指标追踪。
- 15:34–15:36 期间，把 CronJob 临时设为每分钟执行，自动生成了 `venue-usage-report-cron-29951014`、`...29951015`、`...29951016` 三个 Job，全部 `Complete`；随后恢复为 `0 2 * * *`。
- 单节点环境中 DaemonSet 为 `1/1`；如果集群有两个节点，它会随节点数变为 `2/2`，Dashboard 查询不需要修改。

### 4.5 结论

实验 B 中，Dashboard 的 Deployment、StatefulSet、Job、CronJob、DaemonSet 面板与 `kubectl get` 输出逐项一致：

- Deployment / StatefulSet 的期望副本和可用副本能对上；
- 手动 Job 和 CronJob 自动生成的 Job 都能在 Job 面板中看到；
- CronJob 的上次调度时间与 `kubectl get cronjob` 的 `LAST SCHEDULE` 一致；
- DaemonSet 的期望 Pod 数、就绪 Pod 数和节点数一致；
- Pod 重启次数为 0，和 `kubectl get pods` 的 `RESTARTS` 一致。

这说明 kube-state-metrics 提供的对象状态可以用于判断 Lab 2 工作负载是否按预期运行，而不必每次都手动执行 `kubectl get`。

## 5. 本部分说明与依赖

- Dashboard 的 API 面板依赖徐润杰负责的 Micrometer Prometheus 指标，指标端点为 `/actuator/prometheus`，指标名以实际暴露为准（本 Dashboard 使用 `http_server_requests_seconds_*`）。
- Prometheus、Grafana、kube-state-metrics 的正式安装和 ServiceMonitor 由施钧凯负责；本 Dashboard 只消费 Prometheus 数据源，不重复部署监控组件。
- 本地验证使用单节点 Docker Desktop Kubernetes；正式小组环境如果是双节点，DaemonSet 会显示 `2/2`，其余查询不变。
- 截图中的时间范围是 2026-12-12 15:33–15:42；截图和 PromQL 结果、`kubectl get` 输出均来自同一次实验。
