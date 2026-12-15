# 云原生软件技术 Lab 3：场地预约系统可观测性实践实验报告

源码仓库为 [GloryShenHua/cloud-native](https://github.com/GloryShenHua/cloud-native)。

---

## 1. 实验环境介绍

本实验在保留 Lab 1 容器化与 Lab 2 Kubernetes 工作负载编排成果的基础上，使用 Helm 部署 `kube-prometheus-stack`（Prometheus Operator、Prometheus、Grafana、kube-state-metrics、node-exporter），为场地预约系统建立完整的可观测性链路。

### 1.1 集群与监控组件环境配置

| 环境属性 | 集成联调环境（Colima K3s） | 阶段开发验证环境 |
|---|---|---|
| **Kubernetes 运行环境** | Colima 内置 K3s 单节点集群（macOS Virtualization.Framework，Ubuntu 24.04.4 LTS） | Docker Desktop kind 单节点；Docker Desktop Kubernetes 单节点 |
| **Kubernetes 版本** | Server: `v1.35.0+k3s1`；Client (`kubectl`): `v1.37.2` | `v1.37.0` / `v1.36.1` |
| **节点与资源配置** | 1 节点 `colima`（`control-plane`，`aarch64`），分配 **4 CPU / 6 GiB 内存 / 20 GiB 磁盘** | 单节点本地集群 |
| **容器运行时与存储** | `docker://29.5.2`；默认 StorageClass `local-path` | `containerd` |
| **Helm 版本** | `v3.17.3` | — |
| **观测栈 Chart 与版本** | `kube-prometheus-stack` **`96.2.1`**（App Version **`v0.95.2`**），含 Prometheus `v3.17.0`、Grafana `v13.4.0`、kube-state-metrics `v2.21.0` | `kube-prometheus-stack` `94.5.0` / 独立部署 `prom/prometheus:v2.54.1` & `grafana:11.5.2` |
| **业务与监控命名空间** | 业务命名空间：`venue-booking`；可观测性命名空间：`monitoring` | 同左 |

> **资源说明**：受本地虚拟机总内存（6 GiB）限制，本组在单节点集群上完成全链路可观测性部署与实验，并通过 Helm values 关闭 Alertmanager 以降低内存开销（详见 §2.2）。

### 1.2 集群节点、Helm Release 与 Pod 运行证据

在集成联调集群上执行 `kubectl get nodes -o wide`、`helm list -n monitoring` 与 `kubectl get pods,svc -n monitoring` 的实际输出如下：

```text
$ kubectl get nodes -o wide
NAME     STATUS   ROLES           AGE   VERSION        INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
colima   Ready    control-plane   35d   v1.35.0+k3s1   192.168.5.1   <none>        Ubuntu 24.04.4 LTS   6.8.0-117-generic   docker://29.5.2

$ helm list -n monitoring
NAME	NAMESPACE 	REVISION	UPDATED                             	STATUS  	CHART                       	APP VERSION
kps 	monitoring	1       	2026-12-12 16:42:16.256357 +0800 CST	deployed	kube-prometheus-stack-96.2.1	v0.95.2

$ kubectl get pods -n monitoring -o wide
NAME                                                  READY   STATUS    RESTARTS   AGE   IP            NODE     NOMINATED NODE   READINESS GATES
kps-grafana-5bbf8d9bd8-49whw                          3/3     Running   0          16m   10.42.0.41    colima   <none>           <none>
kps-kube-prometheus-stack-operator-75dd879754-m967z   1/1     Running   0          16m   10.42.0.39    colima   <none>           <none>
kps-kube-state-metrics-77dc57d5b4-4sllg               1/1     Running   0          16m   10.42.0.40    colima   <none>           <none>
kps-prometheus-node-exporter-tgcnk                    1/1     Running   0          16m   192.168.5.1   colima   <none>           <none>
prometheus-kps-kube-prometheus-stack-prometheus-0     2/2     Running   0          15m   10.42.0.45    colima   <none>           <none>
```

同时确认 Lab 2 业务工作负载在 `venue-booking` 命名空间全部正常运行，且前端同源代理验证（查询场地、创建场地、预约、冲突拒绝 409、取消预约）与节点巡检 DaemonSet 均已复验通过（`PASS`）。

---

## 2. 可观测性架构

### 2.1 系统与采集架构图

![Lab 3 可观测性架构图](diagrams/lab3-observability-architecture.svg)

图中数据流向分为三条链路：
1. **业务指标链路**：后端 `api` Service 挂载 2 个 Spring Boot Pod（开启 Micrometer Prometheus Registry），暴露 `/actuator/prometheus`；Prometheus Operator 监听 `venue-booking` 命名空间下的 `ServiceMonitor`（`venue-booking-api`）生成抓取配置，由 Prometheus Server 每 15 秒拉取一次两个 API Pod 的指标。
2. **集群与工作负载指标链路**：Prometheus 自动抓取同在 `monitoring` 命名空间的 `kube-state-metrics`（获取 Deployment、StatefulSet、Job、CronJob、DaemonSet、Pod 重启等 K8s 对象状态）、`kubelet/cAdvisor`（获取 Pod CPU 与内存工作集）以及 `node-exporter`（获取节点资源）。
3. **查询与可视化链路**：Grafana 默认连接 Prometheus 数据源（`uid: prometheus`），通过本组自建 Dashboard（`observability/dashboards/venue-booking-lab3-dashboard.json`）执行 PromQL 展示六类核心面板。

### 2.2 观测组件安装、访问与本地环境适配说明

- **安装方式与命名空间**：使用 Helm `v3.17.3` 将 `prometheus-community/kube-prometheus-stack`（Release 名 `kps`）安装到独立命名空间 `monitoring`，配置文件保存在 [`observability/kube-prometheus-stack-values.yaml`](../observability/kube-prometheus-stack-values.yaml)。
- **本地访问方式**：不向集群外暴露监控正式入口，实验时使用端口转发在本地访问：
  ```bash
  kubectl port-forward -n monitoring svc/kps-kube-prometheus-stack-prometheus 9090:9090
  kubectl port-forward -n monitoring svc/kps-grafana 3000:80
  ```
  Grafana 默认管理员账号为 `admin`，初始密码从 `kps-grafana` Secret 临时读取仅用于本地登录，不写入文档或截图。
- **为适配本地环境所做的 Helm 配置调整**：
  1. **跨命名空间发现 `ServiceMonitor`**。本组 Chart 渲染出的 `serviceMonitorNamespaceSelector: {}` 允许发现 `venue-booking` 中的监控对象，`serviceMonitorSelectorNilUsesHelmValues: false` 使自动发现范围不限于同 release 的标签。API 的 `ServiceMonitor` 仍带 `release: kps` 作为部署标识。
  2. **关闭 Alertmanager 节省内存**：设置 `alertmanager.enabled: false`，并收紧各监控组件 `requests/limits`，使整套监控栈与 Lab 2 业务栈稳定运行在 6 GiB 内存虚拟机内。
  3. **适配 K3s 单进程控制面**：K3s 将 `controller-manager`、`scheduler`、`etcd`、`kube-proxy` 集成在单一服务端进程中，不单独监听独立抓取端口，因此在 values 中禁用这四项默认抓取配置，避免 Targets 中出现无意义失效端点。
  4. **DaemonSet 端口兼容性**：本组 Lab 2 的节点巡检 DaemonSet（`node-api-healthcheck`）使用 `busybox` 在容器网络内轮询 `http://api:8080/actuator/health`，不使用主机网络或 `9100` 端口，因此与 `kube-prometheus-stack` 自带的 `prometheus-node-exporter`（使用 `:9100`）完全无冲突，两者均正常运行。

---

## 3. 指标接入与采集

### 3.1 业务 API 指标接入方案

1. **依赖引入**：在 [`backend/pom.xml`](../backend/pom.xml) 中引入 `io.micrometer:micrometer-registry-prometheus`，无需手写大量埋点代码即可自动采集 Spring MVC HTTP 请求指标与 JVM 指标。
2. **端点暴露与直方图开启**：在 [`backend/src/main/resources/application.yaml`](../backend/src/main/resources/application.yaml) 中配置：
   ```yaml
   management:
     endpoints:
       web:
         exposure:
           include: health,prometheus
     metrics:
       distribution:
         percentiles-histogram:
           http.server.requests: true
   ```
   - 开放 `/actuator/prometheus` 供 Prometheus 拉取指标（仅通过集群内部 `ClusterIP` Service 访问，不对外暴露）。
   - 开启 `http.server.requests` 直方图桶（`_bucket`），支持在 Prometheus/Grafana 中使用 `histogram_quantile(0.95, ...)` 估算 P95 响应时间。
   - Spring MVC 自动按路由模板聚合 `uri` 标签（例如 `/api/venues/{id}`），不包含预约人姓名或查询参数等敏感及高基数标签。

### 3.2 主要指标

| 指标名称 | 来源组件 | 类型 | 主要标签 | 含义 |
|---|---|---|---|---|
| `up` | Prometheus | Gauge | `namespace`、`service`、`pod`、`instance` | 目标最近一次 scrape 是否成功（`1` 为 `UP`） |
| `http_server_requests_seconds_count` | Micrometer / Actuator | Counter（直方图计数） | `uri`、`method`、`status`、`pod` | 累计完成的 HTTP 请求总数 |
| `http_server_requests_seconds_sum` | Micrometer / Actuator | Counter（直方图总和） | 同 `_count` | HTTP 请求累计处理总耗时（秒） |
| `http_server_requests_seconds_bucket` | Micrometer / Actuator | Histogram 桶 | 同 `_count`、`le` | 耗时 ≤ `le` 阈值的请求数，用于计算 P95 |
| `container_cpu_usage_seconds_total` | kubelet / cAdvisor | Counter | `namespace`、`pod`、（CRI 下含 `container`） | Pod/容器累计消耗 CPU 时间（秒） |
| `container_memory_working_set_bytes` | kubelet / cAdvisor | Gauge | `namespace`、`pod`、（CRI 下含 `container`） | Pod/容器当前工作集内存（字节） |
| `kube_deployment_spec_replicas` / `kube_deployment_status_replicas_available` | kube-state-metrics | Gauge | `namespace`、`deployment` | Deployment 期望副本数与可用副本数 |
| `kube_statefulset_replicas`、`kube_statefulset_status_replicas_available`、`kube_statefulset_status_replicas_ready` | kube-state-metrics | Gauge | `namespace`、`statefulset` | StatefulSet 期望、可用与就绪副本数 |
| `kube_pod_container_status_restarts_total` | kube-state-metrics | Counter | `namespace`、`pod` | Pod 容器累计重启次数 |
| `kube_job_complete`、`kube_job_failed`、`kube_job_status_active` | kube-state-metrics | Gauge | `namespace`、`job_name`、终态的 `condition` | Job 的完成与失败条件，以及运行中的 Pod 数 |
| `kube_job_owner` | kube-state-metrics | Gauge | `namespace`、`job_name`、`owner_kind`、`owner_name` | 将 Job 与生成它的 CronJob 对应起来 |
| `kube_cronjob_status_last_schedule_time` / `active` | kube-state-metrics | Gauge | `namespace`、`cronjob` | CronJob 最近调度 Unix 时间戳与当前活跃数 |
| `kube_daemonset_status_desired_number_scheduled` / `number_ready` | kube-state-metrics | Gauge | `namespace`、`daemonset` | DaemonSet 期望调度数与就绪副本数 |
| `kube_node_info` | kube-state-metrics | Gauge | `node` | 集群节点信息，用于与巡检覆盖范围对照 |

### 3.3 `ServiceMonitor` 配置与 Targets 验证

在 [`k8s/21-api-servicemonitor.yaml`](../k8s/21-api-servicemonitor.yaml) 中声明 `ServiceMonitor`：

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: venue-booking-api
  namespace: venue-booking
  labels:
    app: api
    release: kps
spec:
  selector:
    matchLabels:
      app: api
  namespaceSelector:
    matchNames:
      - venue-booking
  endpoints:
    - port: http
      path: /actuator/prometheus
      interval: 15s
      scrapeTimeout: 5s
```

- **选择 `ServiceMonitor` 的理由**。Lab 2 已经定义了标签为 `app: api`、端口名为 `http` 的 `api` Service。`ServiceMonitor` 复用该 Service 发现 API Pod，生成的抓取序列带有 `service="api"` 和对应的 `pod` 标签。 
- **Targets 验证结果**：Prometheus 活跃抓取目标共 **13 个，全部为 `UP`（13/13）**；其中 `serviceMonitor/venue-booking/venue-booking-api/0` 精确对应 API 的 2 个副本（`pod="api-594d9b9c7f-59gcz"` 与 `pod="api-594d9b9c7f-lv67k"`），数量与 API 副本数（`replicas: 2`）完全一致。

![Prometheus Targets 页面显示 venue-booking-api 2/2 UP](screenshots/lab3/kps-targets.png)

---

## 4. Grafana Dashboard 说明

本组自建 Dashboard 已导出至 [`observability/dashboards/venue-booking-lab3-dashboard.json`](../observability/dashboards/venue-booking-lab3-dashboard.json)，共包含 **11 个面板**，完整覆盖实验指导书要求的所有 **6 类面板**。

![最终 Grafana Dashboard 在本地的总览](screenshots/lab3/dashboard-final.png)


### 4.1 面板明细、PromQL 与观测结果

查询编号对应报告末尾的完整表达式，与仓库 Dashboard JSON 的面板和查询一一对应。

| 类别 | 面板名称 | PromQL | 含义与观测结果 |
|---|---|---|---|
| 请求量 | API 请求速率 · 按接口和状态码 | [面板 1](#面板-1) | 区分查询 200、预约 201 和冲突 409，同时展示总速率。实验 A 稳定负载时总速率约 12 req/s |
| 请求量 | API 请求速率 · 按 Pod | [面板 2](#面板-2) | 实验 A 中两个副本分担流量，实验 C 缩容后流量由剩余副本承接 |
| 错误 | 错误请求比例 · 4xx / 5xx | [面板 3](#面板-3) | 用同一业务请求速率作分母，分别展示合计、409 和 5xx。实验 A 中 409 约三分之一，5xx 为 0% |
| 响应时间 | API 响应时间 · P95 与平均 | [面板 4](#面板-4) | 按接口估算 P95，同时显示全局平均耗时。实验 A 的全部业务请求 P95 见 §5.1 |
| 资源使用 | Pod CPU 使用 | [面板 5](#面板-5) | 按 Pod 展示 CPU 核数，应用 Pod 的 CPU 随实验负载上升 |
| 资源使用 | Pod 内存使用 | [面板 6](#面板-6) | 展示业务命名空间各 Pod 的内存工作集。实验 A 结束后，API Pod 内存仍高于空闲基线 |
| 工作负载状态 | Deployment / StatefulSet 副本 | [面板 7](#面板-7) | 正常时 API 与前端各 2 个可用副本，数据库 1 个可用副本。旧版 KSM 缺少数据库可用副本指标时显示就绪副本 |
| 工作负载状态 | Pod 重启次数 | [面板 8](#面板-8) | 按 Pod 汇总容器重启计数。实验 B 记录中的运行 Pod 重启数均为 0 |
| 后台任务 | Job / CronJob 执行结果 | [面板 9](#面板-9) | 按 Job 终态统计成功和失败，并用 CronJob 所有者筛出定时任务的结果。数字反映当前保留的 Job |
| 后台任务 | CronJob 上次调度时间 | [面板 10](#面板-10) | 将最近调度时间转换成 Grafana 显示的毫秒时间戳。实验 B 的上次调度时间与 Kubernetes 一致 |
| 后台任务 | DaemonSet 期望 / 就绪 / 节点数 | [面板 11](#面板-11) | 实验 B 单节点集群的期望、就绪与节点数均为 1 |

阶段验证中的接口和工作负载截图对应实验 B 的原始环境。最终 Dashboard 的终态与所有者口径使用上表所列查询。

![阶段验证的 API 请求速率、错误比例与响应时间面板](screenshots/lab3/dashboard-api.png)

![阶段验证的工作负载状态、重启与后台任务面板](screenshots/lab3/dashboard-jobs.png)

### 4.2 查询设计要点说明

1. **计算方式说明**：
   - **请求速率**：使用 `rate(..._count[窗口])` 对单调递增计数器求每秒平均增量后按维度求和（`sum by (...)`）。
   - **错误比例**：把错误请求速率除以总业务请求速率，分别展示 4xx/5xx 合计、预约冲突 409 和服务端 5xx。对应状态无样本且有业务流量时显示 0，空闲窗口留空。
   - **响应时间**：对多副本 Pod 的 `_bucket` 必须先在 `rate()` 后按 `sum by (le, ...)` 聚合桶计数，再调用 `histogram_quantile(0.95, ...)` 计算全局分位数，切忌先算单 Pod 分位数再求平均。
2. **`rate()` 时间窗口选择**：
   - Dashboard 中统一采用 `[5m]` 窗口（约 20 个 `15s` 抓取样本），可有效平滑短时波动并适配大盘 15–30 分钟的浏览尺度；
   - 在针对数分钟短时压测与扩缩容的实验脚本（实验 A 与实验 C）中，同时采用 `[2m]` 窗口（约 8 个 `15s` 样本），兼顾采样稳定性与对 2 分钟级别副本变更的快速响应灵敏度。
3. **与 Lab 2 资源设计的对应关系**：资源与状态面板严格按 `namespace="venue-booking"` 聚合，将 Lab 2 中“无状态双副本 `frontend` + `api`、`StatefulSet` 单副本 `database`、每节点巡检 `DaemonSet`、利用率报告 `Job`/`CronJob`”一一映射到可视化面板，实现了业务指标、容器资源与 K8s 编排状态的联动观测。

---

## 5. 观测实验与结果分析

### 5.1 实验 A：正常业务负载观测（徐润杰）

- **实验目的**：观察持续读请求（场地查询 `200`）、正常写请求（创建预约 `201`）和必然冲突写请求（重复时段预约 `409`）下的 API 速率、错误比例、P95 响应时间、多副本流量分布以及容器 CPU/内存变化。
- **操作步骤与负载脚本**：在集群内通过临时 Pod 运行 [`scripts/load-test.py`](../scripts/load-test.py)（使用 HTTP 短连接访问 `http://api:8080`，每轮 0.25 秒依次执行 `GET /api/venues?limit=20`、`POST /api/reservations`、以及针对刚创建时段的重复 `POST /api/reservations`）。先执行 8 秒预热，空窗 130 秒建立基线后，再执行 240 秒正式负载：
  ```bash
  kubectl -n venue-booking exec -i lab3-load -- python3 - \
    --url http://api:8080 --duration 240 --interval 0.25 < scripts/load-test.py
  ```
- **实验时间范围**：`2026-12-07 14:10:28` 至 `14:14:28`（北京时间）；Dashboard 展示范围 `14:08:28` 至 `14:16:43`。
- **实测数据与截图**：240 秒正式负载共发出 **2,877 次**业务请求（平均 `11.99 req/s`，`unexpectedResponses = 0`），其中 `200`、`201`、`409` 各 **959 次**。

| 指标 | 14:10:24 负载前 | 14:13:08 负载中 | 14:16:33 停止后 |
|---|---:|---:|---:|
| API 请求速率（req/s） | `0` | `12.06` | `0` |
| `409` 比例 / `5xx` 比例 | 无样本 | `33.41%` / `0%` | 无样本 |
| 响应时间 P95（ms） | 无样本 | `5.35` | 无样本 |
| 两 API Pod 请求速率（req/s） | `0 / 0` | `5.94 / 6.11` | `0 / 0` |
| 两 API Pod CPU（mCPU） | `10.54 / 9.38` | `42.96 / 45.07` | `6.53 / 6.44` |
| 两 API Pod 内存（MiB） | `234.53 / 230.07` | `248.08 / 240.74` | `252.22 / 239.41` |

![实验 A Grafana 面板曲线](screenshots/lab3/experiment-a-dashboard.png)

- **结果解释**：
  - 状态码 `200`、`201`、`409` 各占约 `4 req/s`（`409` 占比 `33.41%`），严格符合每轮 1 读 + 1 成功写 + 1 冲突写的脚本逻辑，`5xx` 为 `0%`，证明冲突检测稳定生效且无服务端故障；
  - 短连接请求在 `api` Service 下均匀分流到两个 Pod（`5.94` vs `6.11 req/s`），CPU 随负载同步抬升并在停压后回落，而 JVM 内存工作集受垃圾回收周期影响回落较慢，符合 Java 应用特征。

最终配置在用同一脚本完成 30 秒回归，`200`、`201`、`409` 各 120 次，非预期响应数为 0。

---

### 5.2 实验 B：Kubernetes 工作负载观测（刘和鑫）

- **实验目的**：利用 `kube-state-metrics` 指标观测 Lab 2 部署的 `Deployment`、`StatefulSet`、`Job`、`CronJob` 和 `DaemonSet`，并与 `kubectl get` 输出逐项核对一致性。
- **实验时间范围**：`2026-12-12 15:31` 至 `15:42`（北京时间）。
- **操作步骤**：
  1. 执行 `kubectl -n venue-booking get deployment,statefulset,daemonset,job,cronjob -o wide` 记录基准；
  2. 手动触发一次场地利用率报告 Job：`kubectl -n venue-booking create job --from=cronjob/venue-usage-report-cron lab3-report-manual-standalone`，等待 `Complete`；
  3. 临时将 `venue-usage-report-cron` 调度周期修改为 `* * * * *`，观察自动调度生成 3 个 Job 并全部完成后恢复为每日凌晨 `0 2 * * *`；
  4. 运行 [`scripts/lab3-experiment-b.sh`](../scripts/lab3-experiment-b.sh) 对照 Prometheus 查询结果与 `kubectl get`。
- **对照结果与截图**：

| 观测对象 | `kubectl get` 实际输出 | Prometheus 指标结果 | 一致性 |
|---|---|---|---|
| Deployment `api` / `frontend` | 均 `2/2` READY，AVAILABLE `2` | `spec_replicas=2`，`replicas_available=2` | 一致 |
| StatefulSet `database` | `1/1` READY | `statefulset_replicas=1`，`replicas_ready=1` | 一致 |
| DaemonSet `node-api-healthcheck` | DESIRED `1`，READY `1` | `desired_number_scheduled=1`，`number_ready=1`，`count(kube_node_info)=1` | 一致 |
| 手动 & CronJob 生成的 Job | 手动 1 个 + 自动 3 个均 `Complete` | `succeeded=4`，`failed=0`，`active=0` | 一致 |
| CronJob `venue-usage-report-cron` | LAST SCHEDULE `15:36`，ACTIVE `0` | `last_schedule_time` 换算为 `15:36:00`，`active=0` | 一致 |
| Pod 重启次数 | 全部 `RESTARTS=0` | `kube_pod_container_status_restarts_total=0` | 一致 |

![实验 B 工作负载与任务面板对比](screenshots/lab3/dashboard-workloads.png)

- **结果解释**：记录中的工作负载状态在 Prometheus/Grafana 中与 `kubectl get` 一致。实验初期，Events 帮助定位了 `venue-usage-report-sql` ConfigMap 缺失的挂载问题，补齐后重试成功。最终大盘以 `Complete` 和 `Failed` 条件判断 Job 成败，并用 `kube_job_owner` 单独统计定时任务生成的 Job。

复验时按部署说明触发了一个手动报告 Job，并等待 `venue-usage-report-cron` 自动生成 Job。另用反向日期触发一个预期失败的手动 Job。Kubernetes 与新面板读数均为成功 2、失败 1、运行中 0，按 CronJob 来源筛选后为定时成功 1、定时失败 0。`database` 的可用副本指标为 1，CronJob 已恢复每天 02:00 调度。

---

### 5.3 实验 C：故障或变化观测——API 副本扩缩容 `2 → 1 → 2`（施钧凯）

- **实验目的**：在持续业务负载下动态调整 `deployment/api` 副本数（`2 → 1 → 2`），通过 Prometheus 与 Grafana 观测可用副本数、抓取目标数（`up`）、各 Pod 请求分布、CPU 资源与业务错误率的变化，验证系统平滑缩容、单副本承压及扩容恢复能力。
- **操作步骤与自动化脚本**：运行 [`scripts/lab3-experiment-c.sh`](../scripts/lab3-experiment-c.sh)，在 `venue-booking` 命名空间启动 `lab3-exp-c` 负载 Pod 持续 400 秒（每 0.25 秒向 `http://api:8080` 发送读/写/冲突请求）：
  1. 维持 `replicas=2` 基线运行约 105 秒；
  2. 执行 `kubectl -n venue-booking scale deployment/api --replicas=1` 缩容并持续运行 135 秒；
  3. 执行 `kubectl -n venue-booking scale deployment/api --replicas=2` 扩容恢复并等待负载结束；
  4. 冷却采样 45 秒后执行 `backend/scripts/smoke.py --via-frontend` 复验全链路业务恢复正常。
- **实验时间线（北京时间，2026-12-12）**：

| 阶段 / 事件 | 时间点 | 集群状态与观测现象 |
|---|---|---|
| **负载启动（基线 `2` 副本）** | `16:46:38` | `api-594d9b9c7f-59gcz` 与 `api-594d9b9c7f-ps4n2` 双副本就绪，`up` 目标数 = `2` |
| **执行缩容命令（`2 → 1`）** | `16:48:23` | `ps4n2` 进入 `Terminating` 并从 Endpoints 摘除 |
| **指标观测到缩容变化** | `16:48:38` | 15 秒后，`available_replicas` 与 `up` 目标数由 `2` 降至 `1`。`59gcz` 的请求速率随后逐步上升，在 `16:50:23` 的采样点达到 `12.02 req/s` |
| **执行扩容命令（`1 → 2`）** | `16:50:39` | 触发新增第 2 个副本 `api-594d9b9c7f-lv67k` |
| **新副本就绪** | `16:50:51` | 耗时 12 秒通过 `/actuator/health` 就绪探针，恢复 `2/2` READY |
| **指标恢复 `2` 目标与分流** | `16:50:53`–`16:51:08` | `up` 目标数于 `16:50:53` 恢复为 `2`，`available_replicas` 于 `16:51:08` 恢复为 `2`；`lv67k` 开始分担流量（逐步升至 `5.67 req/s`），`59gcz` 请求速率回落至 `6.38 req/s`（CPU 回落至 `44 mCPU`） |
| **负载结束与冷却复验** | `16:53:16`–`16:54:01` | 400 秒共完成 **4,767 次**请求（`200`/`201`/`409` 各 `1,589` 次），**`unexpectedResponses = 0`**；扩缩容后前端代理冒烟验证 `PASS` |

- **关键指标对比表（来自 Prometheus `query_range`, step=15s）**：

| 指标（`[2m]` 窗口） | 基线末 (`16:48:23`, 2副本) | 单副本稳定 (`16:50:23`, 1副本) | 扩容后稳定 (`16:53:08`, 2副本) |
|---|---:|---:|---:|
| `available_replicas` | `2` | `1` | `2` |
| `sum(up{service="api"})` | `2` | `1` | `2` |
| `59gcz` 请求速率 (req/s) | `5.393` | `12.021` | `6.374` |
| `ps4n2` / `lv67k` 请求速率 (req/s) | `4.955` (ps4n2) | `0` | `5.600` (lv67k) |
| `59gcz` CPU (cores) | `0.077` | `0.091` | `0.048` |
| `ps4n2` / `lv67k` CPU (cores) | `0.076` (ps4n2) | `0` | `0.065` (lv67k) |
| `409` 比例 / `5xx` 比例 | `33.32%` / `0.00%` | `33.33%` / `0.00%` | `33.44%` / `0.00%` |
| 响应时间 P95 (ms) | `16.17` | `9.07` | `11.22` |

![实验 C Prometheus 多副本请求分布、可用副本数与 UP 目标数变化曲线](screenshots/lab3/experiment-c-promql.png)

![实验 C Grafana Dashboard 全景面板截图（16:45–16:54 CST）](screenshots/lab3/experiment-c-grafana.png)

实验 C 截图来自 Colima 联调环境，侧重扩缩容与业务流量。该时间窗的 CronJob 面板缺少调度样本，任务调度结果见实验 B 的独立 Docker Desktop 记录。

- **现象解释与恢复机制**：
  1. **为什么扩缩容全程零失败请求（`unexpectedResponses=0`、`5xx=0%`）？**
     缩容后，剩余的就绪副本继续承接 Service 流量。新增的 `lv67k` 通过 `/actuator/health` 就绪探针后开始接收新的连接。此次压测没有记录到业务中断，扩容后前端代理冒烟复验通过。
  2. **为什么单副本切换后 `59gcz` 速率呈斜坡上升而非瞬间翻倍？**
     PromQL 中的 `rate(...[2m])` 计算过去 2 分钟的平均速率。基线负载持续约 105 秒，窗口仍包含负载开始前的样本。缩容后，旧的双副本样本逐渐离开窗口，曲线随之升到约 `12.02 req/s`。


---

## 6. 总结与反思

1. **本组 Dashboard 能回答和还回答不了哪些“系统运行得怎么样”的问题？**
   - **能回答**：当前业务吞吐（QPS）是多少、哪些接口发生了 4xx/5xx 异常、P95 响应延迟是否恶化、各 API Pod 是否均匀分担流量、Pod CPU/内存压力如何、是否存在 Pod 重启、各 Deployment/StatefulSet/DaemonSet 副本是否齐备，以及后台批处理 Job/CronJob 的执行成功/失败情况。
   - **还回答不了**：无法定位**某一次具体慢请求或错误请求**卡在哪一段 SQL 或哪个 Java 方法；无法判断 409 冲突是由哪个具体用户/场地/时间段频繁触发的（指标刻意排除了高基数业务字段）；无法直接查看 PostgreSQL 内部连接池等待队列与行锁（`SELECT ... FOR UPDATE`）争抢耗时。
2. **仅靠指标难以定位的问题，还需要日志（Logs）或追踪（Traces）提供哪些信息？**
   - **日志（Logs）**：当某次 `5xx` 或 `400` 比例突然升高时，指标只能告诉我们“哪个接口出错变多了”，必须借助带时间戳、Pod 标识和请求上下文的日志（如 `ApiErrorHandler` 异常日志、PostgreSQL 慢查询/死锁日志）才能看到具体的错误原因和堆栈。
   - **分布式追踪（Traces）**：当 P95 响应时间出现尖刺时，追踪（如 OpenTelemetry Trace）可以把一次请求拆解成 `Nginx 反向代理 -> Spring Controller -> BookingService 行锁等待 -> PostgreSQL SQL 执行` 各 Span 的精确耗时，快速定位瓶颈究竟在网络、JVM GC 还是数据库行锁竞争。
3. **本组认为最有用的面板或查询及原因**：
   - **“API 请求速率 · 按 Pod”**（`sum by (pod) (rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*"}[5m]))`）与 **“API 响应时间 P95”** 的组合最有价值：前者能够一眼识别 Kubernetes `Service` 负载均衡是否生效、扩缩容时流量是否成功迁移以及是否存在长连接导致的单点倾斜；后者比平均值更能暴露少数被行锁阻塞或 GC 影响的慢请求长尾问题。

---

## 7. 小组分工与问题解决

### 7.1 小组分工与提交记录

| 成员 | 负责内容 | 核心改动文件 | 对应 Git 提交 |
|---|---|---|---|
| **徐润杰** | **业务指标接入 + 实验 A（正常负载）**：为 Spring Boot 引入 Micrometer Prometheus Registry，暴露 `/actuator/prometheus` 与直方图；编写集群内短连接负载脚本并完成实验 A 观测与分析 | `backend/pom.xml`、`application.yaml`、`scripts/load-test.py`、`docs/lab3-experiment-a.md`、Targets 与实验 A 截图 | `66c4ca4`、`299a721` |
| **刘和鑫** | **Grafana Dashboard + 实验 B（工作负载）**：设计并导出覆盖六类 11 个面板的 Dashboard；编写实验 B 证据采集脚本，完成 Deployment/StatefulSet/Job/CronJob/DaemonSet 指标与 `kubectl get` 逐项对照 | `observability/dashboards/venue-booking-lab3-dashboard.json`、`scripts/lab3-experiment-b.sh`、`docs/lab3-liuhexin-section.md`、Dashboard 截图 | `535f16d` |
| **施钧凯** | **监控部署与联调 + 实验 C（扩缩容）+ 最终合稿**：部署 `kube-prometheus-stack` 至 `monitoring` 命名空间，配置 API `ServiceMonitor` 并验证双副本 `UP`；编写并执行实验 C（`2→1→2` 扩缩容压测）；合并更新总 README 与 Lab 3 实验报告 | `observability/kube-prometheus-stack-values.yaml`、`k8s/21-api-servicemonitor.yaml`、`scripts/lab3-experiment-c.sh`、`docs/diagrams/lab3-observability-architecture.svg`、`README.md`、`docs/lab3-report.md/.pdf` | `09d55ff` |

### 7.2 实验中遇到的主要问题与解决过程

1. **Colima K3s 与 containerd CRI 下 cAdvisor 容器标签差异导致资源面板无数据**
   - **现象**：在 Docker Desktop / kind（containerd CRI）环境下，`sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="venue-booking", container!="", container!="POD"}[5m]))` 正常返回数据；但在 Colima K3s（Docker `29.5.2` + cgroupfs）环境下查询结果为空。
   - **原因**：在 Docker + cgroupfs 驱动的 K3s 节点上，cAdvisor 直接以 Pod cgroup 层级暴露指标，系列标签中只有 `namespace` 和 `pod`，**不含 `container` 标签**。
   - **解决**：在 [`venue-booking-lab3-dashboard.json`](../observability/dashboards/venue-booking-lab3-dashboard.json) 的 CPU 与内存面板中使用 PromQL `or` 回退表达式（`...{container!="",container!="POD"} or ...{container="",pod!=""}`），同时兼容 containerd 与 Docker/K3s 环境。
2. **跨命名空间 `ServiceMonitor` 未被 Prometheus 自动加载**
   - **现象**：在 `venue-booking` 命名空间创建 `ServiceMonitor` 后，`kube-prometheus-stack` 默认只匹配带特定 `release` 标签的 `ServiceMonitor`。
   - **解决**：在 [`observability/kube-prometheus-stack-values.yaml`](../observability/kube-prometheus-stack-values.yaml) 中显式设置 `serviceMonitorSelectorNilUsesHelmValues: false`，同时为 `ServiceMonitor` 打上 `release: kps` 标签，确保 Prometheus Operator 稳定热加载并抓取两个 API 副本。
3. **Colima 虚拟机残留历史代理配置导致监控镜像 `ErrImagePull`**
   - **现象**：部署 `kube-prometheus-stack` 时，Pod 因 `proxyconnect tcp: dial tcp 192.168.5.2:49674: connect: connection refused` 无法拉取镜像。
   - **原因**：虚拟机内 `/etc/docker/daemon.json` 与 `/etc/systemd/system/k3s.service.env` 仍残留早期会话的代理端口。
   - **解决**：清理虚拟机内失效代理配置并重启 Docker 与 K3s 服务，保留已有国内镜像加速源，所有监控镜像顺利拉取并启动就绪。
4. **本地 `kubectl port-forward` 观察多副本分流的误区与代理干扰**
   - **现象**：直接通过 `kubectl port-forward svc/api` 发送负载时，所有流量只会落到单个 Pod 上；此外本机存在 `HTTP_PROXY` 环境变量时，访问 `127.0.0.1:30080` 会被误转发至代理。
   - **解决**：实验 A 与实验 C 均在集群内启动负载 Pod，并通过 `Connection: close` 短连接直接访问 `http://api:8080` 以触发 Service 负载均衡；宿主机侧验证与无头浏览器截图时使用 `NO_PROXY=127.0.0.1,localhost` / `--no-proxy-server` 绕过本地代理。
5. **Job 挂载 ConfigMap 缺失与 kind ARM64 镜像摘要兼容**
   - **现象**：实验 B 首次触发报告 Job 时因尚未创建 `venue-usage-report-sql` ConfigMap 导致挂载失败（在 KSM 指标中表现为 `failed=1`）；独立 kind 集群导入多架构镜像时出现摘要缺失提示。
   - **解决**：补齐 ConfigMap 后重试成功；导入 kind 时使用单架构 `linux/arm64` 镜像归档并通过 `kind load image-archive` 导入。

---

## 附录 Dashboard 的完整 PromQL

查询编号与 Dashboard JSON 的 refId 对应。长表达式按空格换行。

### 面板 1

API 请求速率 · 按接口和状态码

```promql
# A {{uri}} · {{status}}
sum by (uri, status) (rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])) > 0

# B 总请求速率
sum(rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m]))
```

### 面板 2

API 请求速率 · 按 Pod

```promql
# A {{pod}}
sum by (pod) (rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])) > 0
```

### 面板 3

错误请求比例 · 4xx / 5xx

```promql
# A 4xx/5xx 合计
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*",
status=~"4..|5.."}[5m])) or vector(0)) /
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])) > 0)

# B 预约冲突 409
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*",
status="409"}[5m])) or vector(0)) /
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])) > 0)

# C 服务端 5xx
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking", uri!~"/actuator/.*",
status=~"5.."}[5m])) or vector(0)) /
(sum(rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])) > 0)
```

### 面板 4

API 响应时间 · P95 与平均

```promql
# A {{uri}} P95
histogram_quantile(0.95, sum by (le, uri)
(rate(http_server_requests_seconds_bucket{namespace="venue-booking", uri!~"/actuator/.*"}[5m])))
> 0

# B 平均
sum(rate(http_server_requests_seconds_sum{namespace="venue-booking", uri!~"/actuator/.*"}[5m]))
/ clamp_min(sum(rate(http_server_requests_seconds_count{namespace="venue-booking",
uri!~"/actuator/.*"}[5m])), 1e-9)
```

### 面板 5

Pod CPU 使用

```promql
# A {{pod}}
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="venue-booking", container!="",
container!="POD"}[5m])) or sum by (pod)
(rate(container_cpu_usage_seconds_total{namespace="venue-booking", container="", pod!=""}[5m]))
```

### 面板 6

Pod 内存使用

```promql
# A {{pod}}
sum by (pod) (container_memory_working_set_bytes{namespace="venue-booking", container!="",
container!="POD"}) or sum by (pod)
(container_memory_working_set_bytes{namespace="venue-booking", container="", pod!=""})
```

### 面板 7

Deployment / StatefulSet 副本

```promql
# A {{deployment}} 期望
kube_deployment_spec_replicas{namespace="venue-booking"}

# B {{deployment}} 可用
kube_deployment_status_replicas_available{namespace="venue-booking"}

# C {{statefulset}} 期望
kube_statefulset_replicas{namespace="venue-booking"}

# D {{statefulset}} 可用
kube_statefulset_status_replicas_available{namespace="venue-booking"} or
kube_statefulset_status_replicas_ready{namespace="venue-booking"}
```

### 面板 8

Pod 重启次数

```promql
# A {{pod}}
sum by (pod) (kube_pod_container_status_restarts_total{namespace="venue-booking"})
```

### 面板 9

Job / CronJob 执行结果

```promql
# A 成功
count(max by (namespace,job_name)
(kube_job_complete{namespace="venue-booking",condition="true"}) == 1) or vector(0)

# B 失败
count(max by (namespace,job_name) (kube_job_failed{namespace="venue-booking",condition="true"})
== 1) or vector(0)

# C 运行中
count(max by (namespace,job_name) (kube_job_status_active{namespace="venue-booking"}) > 0) or
vector(0)

# D 定时成功
count((max by (namespace,job_name)
(kube_job_complete{namespace="venue-booking",condition="true"}) == 1) and on(namespace,job_name)
kube_job_owner{namespace="venue-booking",owner_kind="CronJob",owner_name="venue-usage-report-cron"})
or vector(0)

# E 定时失败
count((max by (namespace,job_name) (kube_job_failed{namespace="venue-booking",condition="true"})
== 1) and on(namespace,job_name)
kube_job_owner{namespace="venue-booking",owner_kind="CronJob",owner_name="venue-usage-report-cron"})
or vector(0)
```

### 面板 10

CronJob 上次调度时间

```promql
# A {{cronjob}}
kube_cronjob_status_last_schedule_time{namespace="venue-booking"} * 1000
```

### 面板 11

DaemonSet 期望 / 就绪 / 节点数

```promql
# A {{daemonset}} 期望
kube_daemonset_status_desired_number_scheduled{namespace="venue-booking"}

# B {{daemonset}} 就绪
kube_daemonset_status_number_ready{namespace="venue-booking"}

# C 节点数
count(kube_node_info)
```
