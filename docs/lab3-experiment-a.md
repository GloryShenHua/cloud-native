# Lab 3 业务 API 指标与实验 A

负责人为徐润杰，业务指标和实验 A 的实现提交为 `66c4ca4`。实验沿用 Lab 2 的场地预约系统，观察持续查询、创建预约和冲突拒绝时的请求速率、错误比例、响应时间与两个 API Pod 的资源使用。

## 给组员展示

1. **先看采集。** 打开[指标接入](#指标接入)里的 Targets 截图，指出指标端点、两个 `pod` 标签和 `2/2 UP` 状态。
2. **再看负载。** 打开[实测结果](#实测结果)里的 Grafana 截图，按正式负载的开始和停止时间，说明 `200`、`201`、`409` 各来自哪一步操作，再看 P95、两个 Pod 的流量和资源曲线。
3. **最后交接。** 施钧凯可按下方配置检查抓取，刘和鑫可把[业务查询](#promql)复制到小组 Dashboard。需要现场复跑时，使用[实验 A 复现步骤](#实验-a-复现步骤)。简短汇报可以直接使用已保存的截图。

## 指标接入

后端沿用 Spring Boot Actuator，增加 `micrometer-registry-prometheus` 依赖，在现有 API 端口开放 `/actuator/prometheus`，并为 `http.server.requests` 启用直方图。Spring MVC 按路由模板记录 `uri`，因此不同场地 ID 共用 `/api/venues/{id}` 标签值。预约人和完整查询参数不进入指标标签。 [依赖配置](../backend/pom.xml) · [Actuator 配置](../backend/src/main/resources/application.yaml) · [Spring Boot 指标说明](https://docs.spring.io/spring-boot/3.5/reference/actuator/metrics.html)

选择 `ServiceMonitor`，因为 `venue-booking` 下的 `api` ClusterIP Service 已有稳定的标签和命名端口，可以据此发现各 API Pod。小组联调时，用当前源码重新构建并导入后端镜像，再更新 `api` Deployment。若沿用 Lab 2 的镜像标签，导入后对 `deployment/api` 执行 `rollout restart`，等两个 Pod 就绪。 [镜像构建与导入](../k8s/README.md#11-实验集群环境) · [更新运行中的 Deployment](../k8s/README.md#从旧版-lab-2-升级)

| `ServiceMonitor` 设置 | 本次验证值与联调说明 |
|---|---|
| 命名空间与名称 | `venue-booking/venue-booking-api`。确认 Prometheus 能选择这个命名空间里的 `ServiceMonitor` |
| `metadata.labels.release` | 本次为 `lab3`。小组联调时使用实际安装的 Helm release 名称 |
| `spec.selector.matchLabels` | `app: api`，匹配 `api` Service 标签 |
| `spec.endpoints` | `port: http`、`path: /actuator/prometheus`、`interval: 15s` |

部署后在 Prometheus 执行 `up{namespace="venue-booking",service="api"}`。两个副本就绪时应返回两条值为 `1` 的序列，分别带有不同的 `pod` 标签。若 Targets 中找不到目标，先核对命名空间、release 标签和 Service 选择条件。若目标为 `UP` 但业务查询暂时为空，先访问业务 API，再等 Prometheus 抓取到足够的样本。

![Prometheus Targets 显示两个 API 抓取目标均为 UP](screenshots/lab3/api-targets.png)

| 指标名称 | 来源 | 类型 | 主要标签 | 含义 |
|---|---|---|---|---|
| `up` | Prometheus 抓取结果 | Gauge | `namespace`、`service`、`pod` | 对应目标最近一次抓取是否成功 |
| `http_server_requests_seconds_count` | Spring Boot / Micrometer | 直方图计数 | `uri`、`method`、`status`、`namespace`、`pod` | 该标签组合累计完成的 HTTP 请求数 |
| `http_server_requests_seconds_sum` | Spring Boot / Micrometer | 直方图总和 | 同 `_count` | 累计请求处理时间，单位为秒 |
| `http_server_requests_seconds_bucket` | Spring Boot / Micrometer | 直方图桶 | 同 `_count`，另有 `le` | 处理时间小于或等于桶上界的累计请求数 |
| `container_cpu_usage_seconds_total` | kubelet / cAdvisor | Counter | `namespace`、`pod`、`container` | 容器累计使用的 CPU 时间，单位为秒 |
| `container_memory_working_set_bytes` | kubelet / cAdvisor | Gauge | `namespace`、`pod`、`container` | 容器工作集内存，单位为字节 |

抓取业务指标时，Prometheus 根据 Kubernetes 目标附加 `namespace`、`service` 和 `pod` 标签。

## PromQL

业务指标用 `uri=~"/api/.*"` 限定场地和预约接口。对累计值先用 `rate()` 求速率，再聚合多个 Pod。查询窗口为 `2m`，在每 15 秒抓取一次的设置下通常包含约 8 个采样点。各面板使用相同的时间范围覆盖负载前、负载期间和停止后。

Grafana 的三个业务面板可直接使用下方的请求速率、错误比例和 P95 查询，单位依次为请求每秒、百分比和毫秒。按 Pod 的请求速率和资源查询用于复核实验 A 的分流与资源变化。

### 请求速率及状态码分布

结果单位为请求每秒。`200` 对应读取，`201` 对应创建，`409` 表示冲突拒绝。使用 `sum by (uri, method, status)` 可以继续区分接口和方法。

```promql
sum by (status) (
  rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*"}[2m])
)
```

### 预约冲突与服务端错误比例

两条查询以相应状态码的请求速率为分子、全部业务请求速率为分母，乘以 100 得到百分比。空闲窗口内总请求速率为 0，面板留空。有业务请求且这一类状态码的速率为 0 时，面板显示 0%。

Grafana 面板的第一条序列为 `HTTP 409`。

```promql
100 * (
  sum(rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*",status="409"}[2m]))
  or vector(0)
) / (
  sum(rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*"}[2m])) > 0
)
```

第二条序列为 `HTTP 5xx`。

```promql
100 * (
  sum(rate(http_server_requests_seconds_count{namespace="venue-booking",uri=~"/api/.*",status=~"5.."}[2m]))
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

先用 `kubectl config current-context` 确认当前上下文指向本组的 Lab 2 本地集群。确认两个 `api` 副本已就绪、Prometheus Targets 均为 `UP`，并查看 `venue-booking` 的 CPU 和内存指标。从集群内发请求到 `api:8080`，用新连接观察 Service 的多副本分流。

从仓库根目录用 Bash 执行以下命令。脚本为每次运行新建一个 `Lab3 load test` 专用场地，每轮查询场地列表，创建一个新时段的预约，成功后立即提交同一预约以触发 `409`。实验记录保留在该测试场地，便于复核。 [负载脚本](../scripts/load-test.py)

```bash
kubectl -n venue-booking run lab3-load --restart=Never --image=python:3.12-slim-trixie --command -- sleep 1800
kubectl -n venue-booking wait --for=condition=Ready pod/lab3-load --timeout=120s
kubectl -n venue-booking exec -i lab3-load -- python3 - \
  --url http://api:8080 --duration 8 --interval 0.25 < scripts/load-test.py
sleep 130
kubectl -n venue-booking exec -i lab3-load -- python3 - \
  --url http://api:8080 --duration 240 --interval 0.25 < scripts/load-test.py
```

8 秒预热用于生成业务时间序列。预热结束后留出一个完整的 `2m` 查询窗口以观察空闲基线，再执行四分钟正式负载。核对脚本的 `statusCounts` 中 `200`、`201` 和 `409` 都有记录，且 `unexpectedResponses` 为 `0`。停止负载后继续采集约两分钟，观察请求速率回落。在 Grafana 用脚本的 UTC 起止时间圈定正式负载，切到北京时间时加 8 小时，并将显示范围向前、向后各多留约两分钟。结束后可删除本次创建的客户端 Pod。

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

下表为 Prometheus 在三个时点的查询结果，速率按每个时点之前的 `2m` 窗口计算，时间均为北京时间。Pod 指标按 `api-7b8b6979f4-wpc9v`、`api-7b8b6979f4-w58tt` 的顺序列出。CPU 以毫核表示，`1000 mCPU` 等于 1 核。

| 指标 | 14:10:24 负载前 | 14:13:08 负载中 | 14:16:33 停止后 |
|---|---:|---:|---:|
| API 请求速率（次/秒） | 0 | 12.06 | 0 |
| `409` 比例 | 无业务请求 | 33.41% | 无业务请求 |
| `5xx` 比例 | 无业务请求 | 0% | 无业务请求 |
| 响应时间 P95（毫秒） | 无业务样本 | 5.35 | 无业务样本 |
| 各 Pod 请求速率（次/秒） | 0 / 0 | 5.94 / 6.11 | 0 / 0 |
| 各 Pod CPU（mCPU） | 10.54 / 9.38 | 42.96 / 45.07 | 6.53 / 6.44 |
| 各 Pod 内存工作集（MiB） | 234.53 / 230.07 | 248.08 / 240.74 | 252.22 / 239.41 |

下图显示的北京时间为 14:08:28 至 14:16:43，覆盖正式负载前后的采样。可以先沿横轴定位正式负载的 14:10:28 至 14:14:28，再对照上表的三个采样时点。

![实验 A 的请求速率、错误比例、P95、Pod 分流和资源曲线](screenshots/lab3/experiment-a-dashboard.png)

- **请求和错误。** 负载中三种状态各约 4 次/秒，符合每轮一次查询、一次创建、一次冲突的脚本设计。`409` 来自系统拒绝重复预约。图左的小幅流量来自预热，正式负载开始和结束后曲线都有过渡段，因为 `rate()` 仍统计窗口内的旧样本。
- **耗时和分流。** 稳定负载期间按 15 秒取样，八个 P95 估计值在 5.04 至 5.53 毫秒之间。两个 Pod 都持续有业务请求，说明集群内的短连接通过 `api` Service 分发到了两个副本。
- **资源。** 两个 Pod 的 CPU 使用随负载升高，停止后回到空闲水平。内存工作集在停止后仍高于基线，表明这段采样中的内存回落慢于 CPU，进一步分析内存构成可以结合 JVM 指标。

### 实验中遇到的问题

首次向 kind 导入 Docker 缓存镜像时，containerd 报告部分镜像内容摘要缺失。按 Lab 2 的 ARM64 导入方式，用 `docker image save --platform linux/arm64` 生成单架构归档，再用 `kind load image-archive` 导入，工作负载随后部署成功。
