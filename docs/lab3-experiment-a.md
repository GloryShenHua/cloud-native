# Lab 3 业务 API 指标与实验 A

负责人为徐润杰。实验沿用 Lab 2 的场地预约系统，观察持续查询、创建预约和冲突拒绝时的请求速率、错误比例、响应时间与两个 API Pod 的资源使用。

## 指标接入

后端在已有的 Spring Boot Actuator 上加入 `micrometer-registry-prometheus`，通过现有 API 端口开放 `/actuator/prometheus`，并为 `http.server.requests` 启用直方图。Spring MVC 按路由模板记录 `uri`，因此同一场地详情接口的不同 ID 共用 `/api/venues/{id}`。预约人和完整查询参数不作为指标标签。 [Spring Boot 指标说明](https://docs.spring.io/spring-boot/3.5/reference/actuator/metrics.html)

Kubernetes 中选择 `ServiceMonitor`，因为 `venue-booking` 下的 `api` ClusterIP Service 已有稳定的标签和命名端口 `http`，可以据此发现各 API Pod。抓取路径为 `/actuator/prometheus`，`ServiceMonitor` 的 `release` 标签与监控部署使用的 Helm release 对齐。部署新镜像后，在 Prometheus Targets 中确认两个 API Pod 各有一个 `UP` 的目标。镜像构建和导入方式见 [Lab 2 Kubernetes 部署说明](../k8s/README.md#11-实验集群环境)。

本次验证使用 `venue-booking-api` 这个 `ServiceMonitor`，抓取间隔为 15 秒。Prometheus 在两个 Pod 的独立地址上各抓取到一个 `UP` 目标。

![Prometheus Targets 显示两个 API 抓取目标均为 UP](screenshots/lab3/api-targets.png)

| 指标名称 | 来源 | 类型 | 主要标签 | 含义 |
|---|---|---|---|---|
| `up` | Prometheus 抓取结果 | Gauge | `namespace`、`service`、`pod` | 对应目标最近一次抓取是否成功 |
| `http_server_requests_seconds_count` | Spring Boot / Micrometer | 直方图计数 | `uri`、`method`、`status`、`namespace`、`pod` | 该标签组合累计完成的 HTTP 请求数 |
| `http_server_requests_seconds_sum` | Spring Boot / Micrometer | 直方图总和 | 同 `_count` | 累计请求处理时间，单位为秒 |
| `http_server_requests_seconds_bucket` | Spring Boot / Micrometer | 直方图桶 | 同 `_count`，另有 `le` | 处理时间小于或等于桶上界的累计请求数 |
| `container_cpu_usage_seconds_total` | kubelet / cAdvisor | Counter | `namespace`、`pod`、`container` | 容器累计使用的 CPU 时间，单位为秒 |
| `container_memory_working_set_bytes` | kubelet / cAdvisor | Gauge | `namespace`、`pod`、`container` | 容器工作集内存，单位为字节 |

`namespace`、`service` 和 `pod` 由 Kubernetes 抓取目标附带。启动后先访问业务 API，等待 Prometheus 抓取到对应时间序列，再运行下列查询。

## PromQL

业务指标用 `uri=~"/api/.*"` 限定场地和预约接口。对累计值先用 `rate()` 求速率，再聚合多个 Pod。查询窗口为 `2m`，在每 15 秒抓取一次的设置下通常包含约 8 个采样点。各面板使用相同的时间范围覆盖负载前、负载期间和停止后。

### 请求速率及状态码分布

结果单位为请求每秒。`200` 对应读取，`201` 对应创建，`409` 表示冲突拒绝。使用 `sum by (uri, method, status)` 可以继续区分接口和方法。

```promql
sum by (status) (
  rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*"}[2m])
)
```

### 预约冲突比例

分子为 `409` 请求速率，分母为全部业务请求速率，乘以 100 得到百分比。有业务流量且没有 `409` 样本时显示 0。将 `status="409"` 换成 `status=~"4.."` 或 `status=~"5.."` 可分别查看全部客户端错误或服务端错误比例。

```promql
100 * (
  sum(rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*",status="409"}[2m]))
  or vector(0)
) / (
  sum(rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*"}[2m])) > 0
)
```

### 响应时间 P95

按桶上界 `le` 合并副本的直方图，再估算 P95，乘以 1000 换算为毫秒。 [Prometheus 直方图说明](https://prometheus.io/docs/practices/histograms/)

```promql
1000 * histogram_quantile(0.95, sum by (le) (
  rate(http_server_requests_seconds_bucket{namespace="venue-booking",uri=~"/api/.*"}[2m])
))
```

### 按 API Pod 的请求分布

```promql
sum by (pod) (
  rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*"}[2m])
)
```

### API Pod 使用的 CPU 和内存

```promql
sum by (pod) (
  rate(container_cpu_usage_seconds_total{namespace="venue-booking",container="api"}[2m])
)
```

CPU 单位为核。下方内存查询使用 MiB。

```promql
sum by (pod) (
  container_memory_working_set_bytes{namespace="venue-booking",container="api"}
) / 1024 / 1024
```

## 实验 A 复现步骤

在本组的 Lab 2 本地集群中，确认两个 `api` 副本已就绪、Prometheus Targets 均为 `UP`，并查看 `venue-booking` 的 CPU 和内存指标。从集群内发请求到 `api:8080`，用新连接观察 Service 的多副本分流。

从仓库根目录执行以下命令。脚本为每次运行新建一个 `Lab3 load test` 专用场地，每轮查询场地列表，创建一个新时段的预约，成功后立即提交同一预约以触发 `409`。实验记录保留在该测试场地，便于复核。

```bash
kubectl -n venue-booking run lab3-load --restart=Never --image=python:3.12-slim-trixie --command -- sleep 1800
kubectl -n venue-booking wait --for=condition=Ready pod/lab3-load --timeout=120s
kubectl -n venue-booking exec -i lab3-load -- python3 - \
  --url http://api:8080 --duration 8 --interval 0.25 < scripts/load-test.py
sleep 130
kubectl -n venue-booking exec -i lab3-load -- python3 - \
  --url http://api:8080 --duration 240 --interval 0.25 < scripts/load-test.py
```

8 秒预热用于生成业务时间序列。预热结束后留出一个完整的 `2m` 查询窗口以观察空闲基线，再执行四分钟正式负载。脚本输出 UTC 起止时间、每类请求的状态计数和实验场地 ID。正式负载停止后继续采集约两分钟，观察请求速率回落，并将截图的北京时间与脚本 UTC 时间对应。结束后可删除本次创建的客户端 Pod。

```bash
kubectl -n venue-booking delete pod lab3-load
```

## 实测结果

验证使用 Docker Desktop 上的独立单节点 kind 集群，复用 Lab 2 工作负载清单。Kubernetes 版本为 `v1.37.0`，监控使用 `kube-prometheus-stack` `94.5.0`、Prometheus `3.16.0` 和 Grafana `13.3.2`，API 保持两个副本。经 API 直连和前端代理的冒烟验证均通过，覆盖场地查询、预约、冲突拒绝和取消。Prometheus 在两个 Pod 上均查到了场地详情路由模板 `/api/venues/{id}` 对应的请求计数。

正式负载于 **2026 年 12 月 7 日 14:10:28 至 14:14:28（北京时间）**运行，测试场地 ID 为 `7`，循环间隔为 0.25 秒。客户端记录 2,877 次业务请求，平均约 11.99 次/秒，非预期响应数为 0。场地初始化请求发生在正式负载起点前。

| 请求 | HTTP 状态 | 次数 |
|---|---|---:|
| 查询场地 | `200` | 959 |
| 创建预约 | `201` | 959 |
| 重复预约 | `409` | 959 |

下表为 Prometheus 在三个时点的查询结果，时间均为北京时间。Pod 指标按 `api-7b8b6979f4-wpc9v`、`api-7b8b6979f4-w58tt` 的顺序列出。CPU 以毫核表示，`1000 mCPU` 等于 1 核。

| 指标 | 14:10:24 负载前 | 14:13:08 负载中 | 14:16:33 停止后 |
|---|---:|---:|---:|
| API 请求速率（次/秒） | 0 | 12.06 | 0 |
| `409` 比例 | 无业务请求 | 33.41% | 无业务请求 |
| `5xx` 比例 | 无业务请求 | 0% | 无业务请求 |
| 响应时间 P95（毫秒） | 无业务样本 | 5.35 | 无业务样本 |
| 各 Pod 请求速率（次/秒） | 0 / 0 | 5.94 / 6.11 | 0 / 0 |
| 各 Pod CPU（mCPU） | 10.54 / 9.38 | 42.96 / 45.07 | 6.53 / 6.44 |
| 各 Pod 内存工作集（MiB） | 234.53 / 230.07 | 248.08 / 240.74 | 252.22 / 239.41 |

![实验 A 的请求速率、错误比例、P95、Pod 分流和资源曲线](screenshots/lab3/experiment-a-dashboard.png)

- **请求和错误。** 负载中三种状态各约 4 次/秒，符合每轮一次查询、一次创建、一次冲突的脚本设计。`409` 来自系统拒绝重复预约。图左的小幅流量来自预热，正式负载开始和结束后曲线都有过渡段，因为 `rate()` 仍统计窗口内的旧样本。
- **耗时和分流。** 稳定负载期间按 15 秒取样，八个 P95 估计值在 5.04 至 5.53 毫秒之间。两个 Pod 都持续有业务请求，说明集群内的短连接通过 `api` Service 分发到了两个副本。
- **资源。** 两个 Pod 的 CPU 使用随负载升高，停止后回到空闲水平。内存工作集在停止后仍高于基线，表明这段采样中的内存回落慢于 CPU，进一步分析内存构成可以结合 JVM 指标。

### 实验中遇到的问题

首次向 kind 导入 Docker 缓存镜像时，containerd 报告部分镜像内容摘要缺失。按 Lab 2 的 ARM64 导入方式，用 `docker image save --platform linux/arm64` 生成单架构归档，再用 `kind load image-archive` 导入，工作负载随后部署成功。
