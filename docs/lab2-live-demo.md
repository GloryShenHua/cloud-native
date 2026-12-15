# Lab 2 场地预约系统现场演示

上台前完成部署并保持端口转发。现场先用浏览器展示预约、冲突、取消和重约，再切到终端展示工作负载。手动报告使用现场预约的日期，顺便验证取消的记录没有计入报告。

## 1. 启动 Lab 2

以下命令从仓库根目录运行。准备可用的 Docker Engine 或 Docker Desktop，以及 `kind`、`kubectl`、Bash、`curl`、`openssl`、`python3`。本说明使用独立的双节点 kind 集群和单独的 kubeconfig。macOS 如需安装 kind，可执行 `brew install kind`。[kind 安装与使用](https://kind.sigs.k8s.io/docs/user/quick-start/)

### 在终端 A 建立集群并导入镜像

```bash
docker version
demo_dir="${TMPDIR:-/tmp}/venue-booking-live-demo"
mkdir -p "$demo_dir"
export KUBECONFIG="$demo_dir/kubeconfig"

cat > "$demo_dir/kind.yaml" <<'YAML'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
  - role: worker
YAML

kind create cluster --name venue-demo --config "$demo_dir/kind.yaml" \
  --kubeconfig "$KUBECONFIG" --wait 180s
kubectl config current-context
kubectl wait --for=condition=Ready nodes --all --timeout=180s
kubectl get nodes -o wide
kubectl get storageclass
```

上下文应为 `kind-venue-demo`，两个节点应为 `Ready`，并有默认 StorageClass。复用已建的演示集群时，用 `kind export kubeconfig --name venue-demo --kubeconfig "$KUBECONFIG"` 代替创建命令。

```bash
node_arch=$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.architecture}')
docker build --platform "linux/$node_arch" --provenance=false \
  -t cloud-native-lab1-api:1.0.0 ./backend
docker build --platform "linux/$node_arch" --provenance=false \
  -t cloud-native-lab1-frontend:1.0.0 ./frontend
docker pull --platform "linux/$node_arch" postgres:17-alpine
docker pull --platform "linux/$node_arch" busybox:1.36
kind load docker-image --name venue-demo \
  cloud-native-lab1-api:1.0.0 cloud-native-lab1-frontend:1.0.0 \
  postgres:17-alpine busybox:1.36
```

镜像标签与清单一致，`kind load` 把镜像导入节点的容器运行时。若使用已有的 Colima 或 Docker Desktop Kubernetes，按仓库说明构建和导入镜像，两个终端都连接同一实验集群。巡检数量随符合条件的节点数变化。[仓库的镜像与部署说明](../k8s/README.md)

### 在终端 A 按依赖顺序部署

先创建命名空间和配置。首次启动生成本地实验凭据，已有数据库则继续使用原 Secret。

```bash
kubectl apply -f k8s/00-namespace.yaml -f k8s/01-configmap.yaml
if [ -z "$(kubectl -n venue-booking get secret booking-secret --ignore-not-found -o name)" ]; then
  { printf 'DB_USERNAME=venue_app\nDB_PASSWORD='; openssl rand -hex 24; } |
    kubectl -n venue-booking create secret generic booking-secret --from-env-file=/dev/stdin
fi
```

依次等数据库、API 和前端就绪。API 启动时会执行 Flyway 迁移，创建业务表及报表结果表。

```bash
kubectl apply -f k8s/10-database.yaml
kubectl -n venue-booking rollout status statefulset/database --timeout=180s

kubectl apply -f k8s/20-api.yaml
kubectl -n venue-booking rollout status deployment/api --timeout=180s

kubectl apply -f k8s/30-frontend.yaml -f k8s/40-daemonset.yaml
kubectl -n venue-booking rollout status deployment/frontend --timeout=180s
kubectl -n venue-booking rollout status daemonset/node-api-healthcheck --timeout=120s

kubectl -n venue-booking create configmap venue-usage-report-sql \
  --from-file=k8s/report/venue-usage.sql --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/50-venue-usage-report.yaml
```

复用集群并以相同标签导入更新后的镜像时，在对应 Deployment 已存在的情况下，执行 `kubectl -n venue-booking rollout restart deployment/api deployment/frontend`，再等两者就绪。若复用的是更早的 Lab 2 清单，数据库 `serviceName` 的升级步骤见[旧版升级说明](../k8s/README.md#从旧版-lab-2-升级)。

### 在终端 B 开放浏览器入口

```bash
export KUBECONFIG="${TMPDIR:-/tmp}/venue-booking-live-demo/kubeconfig"
kubectl -n venue-booking port-forward --address 127.0.0.1 svc/frontend 31080:80
```

保持终端 B 开着，用浏览器访问 [场地列表](http://127.0.0.1:31080/)。终端 A 执行以下命令，预期分别看到 `ok`、`apiBaseUrl: "/api"` 和场地 JSON 数组。

```bash
base=http://127.0.0.1:31080
curl -fsS "$base/healthz"
curl -fsS "$base/config.js"
curl -fsS "$base/api/venues?limit=2"
```

清单中的前端 `NodePort` 是 `30080`。本地 kind 使用 `31080:80` 端口转发，浏览器的 `/api` 请求经同源 Nginx 代理到集群内的 `api:8080`。[kind 端口映射说明](https://kind.sigs.k8s.io/docs/user/configuration/#extra-port-mappings)

## 2. 浏览器展示预约流程

打开开发者工具的 **Network**，勾选 **Preserve log**，方便切页后对照 HTTP 响应。全程使用同一个场地和日期。重演时新建不同名称的场地，避免上一次的有效预约占用时段。

| 顺序 | 界面操作 | 可展示的结果 |
| --- | --- | --- |
| 准备场地 | 在「场地列表」点击「新建场地」，填写唯一名称和位置，选择「开放」，保留 `08:00–22:00`，点击「创建场地」 | 列表出现新场地，记下场地编号 |
| 首次预约 | 点击该场地的「预约」，选明天 `10:00–11:00`，填写预约人和用途后提交 | 页面显示「预约成功」，`POST /api/reservations` 返回 `201`，新记录为 `ACTIVE`。记下原预约编号 |
| 冲突拒绝 | 点击「继续预约」，使用同一日期和时段，重新填写用途并提交 | 页面显示「预约时间冲突」，接口返回 `409`，响应的 `error.code` 为 `RESERVATION_CONFLICT` |
| 取消 | 打开「查看该场地预约记录」，找到原预约，点击「取消」并确认 | `POST /api/reservations/{id}/cancel` 返回 `200`，原记录变为「已取消」`CANCELLED` |
| 同时段重约 | 回到同一场地，提交同一天的 `10:00–11:00`，再打开记录页并将状态设为「全部」 | 接口再次返回 `201`，新编号为 `ACTIVE`，旧编号仍为 `CANCELLED` |

浏览器之外也可用仓库自带冒烟脚本走同一前端入口。脚本会自行创建场地，逐项检查 HTTP 状态和业务状态，最终打印 `PASS`、场地编号、已取消预约编号与重约编号。

```bash
python3 backend/scripts/smoke.py --url http://127.0.0.1:31080 --via-frontend
```

## 3. 终端展示工作负载

在终端 A 用资源状态总览说明选型，再挑下面的证据展开。

```bash
kubectl -n venue-booking get deploy,sts,ds,cronjob,job -o wide
kubectl -n venue-booking get pod,svc,pvc -o wide
```

| 类型 | 为什么选它 | 现场看什么 |
| --- | --- | --- |
| `Deployment` | `api` 与 `frontend` 是无状态 HTTP 服务，副本可替换和滚动更新 | 两个 Deployment 都为 `2/2`，API Service 有两个就绪后端 |
| `StatefulSet` | PostgreSQL 需要固定 Pod 标识和持久卷，保持单实例 | `database` 为 `1/1`，Pod 名 `database-0`，`database-data-database-0` 为 `Bound` |
| `DaemonSet` | 从每个符合条件的节点巡检 API，副本数随节点变化 | 双节点环境下两个巡检 Pod 分处不同节点，日志均有 `status=UP` |
| `Job` | 指定日期执行一次场地利用率统计，写库后退出 | 手动报告 Job 为 `Complete`，数据库中可查询到结果 |
| `CronJob` | 每天自动创建同一模板的报告 Job | `0 2 * * *`、`Asia/Shanghai`，每天北京时间 02:00 统计前一自然日 |

### Deployment、StatefulSet 和 DaemonSet

```bash
kubectl -n venue-booking get pod -l app=api -o wide
kubectl -n venue-booking get endpointslice -l kubernetes.io/service-name=api -o wide
kubectl -n venue-booking get pod database-0 -o wide
kubectl -n venue-booking get pvc database-data-database-0
kubectl -n venue-booking get pod -l app=node-api-healthcheck -o wide
kubectl -n venue-booking logs -l app=node-api-healthcheck --prefix --tail=5
```

`EndpointSlice` 展示 API Service 可用的 Pod 地址。对照巡检 Pod 的 `NODE` 列和日志中的节点名。巡检每 30 秒执行一次，刚启动时等一轮再看最新状态。

端口转发保持期间，可用 `BASE_URL=http://127.0.0.1:31080 bash k8s/scripts/verify-frontend-daemonset.sh` 一并验收前端同源代理和巡检覆盖率。

如需进一步展示真实请求分流与数据库 Pod 重建，先完成浏览器流程，再在专用演示集群运行下列脚本。它会写入测试数据并重建 `database-0`，重建期间数据库查询可能短暂中断。

```bash
bash k8s/scripts/verify-db-and-api.sh
```

看三项结果。

- 数据库 Pod UID 改变，PVC UID 保持，重建前后的预约 JSON 一致。
- 同一批 20 次短连接查询在两份 API Pod 日志中均有命中。仓库记录是 `8` 和 `12`，现场分布会随连接调度变化。
- 10 个同时提交到同一场地和时段的请求，预期 `1 × 201`、`9 × 409`。API 在数据库事务中锁定场地行，因此两个副本共用同一冲突判定。

### 手动 Job 与报告数据

按提示输入浏览器演示所用的预约日期和场地编号。脚本用相同的起止日期统计当天，每次生成新的 Job 名。

```bash
printf '预约日期（YYYY-MM-DD） '
read -r demo_date
printf '演示场地编号 '
read -r venue_id
report_job="venue-usage-live-$(date +%s)"
bash k8s/scripts/run-venue-usage-report.sh "$report_job" "$demo_date" "$demo_date"
kubectl -n venue-booking wait --for=condition=Complete "job/$report_job" --timeout=120s
kubectl -n venue-booking get job "$report_job"
kubectl -n venue-booking logs "job/$report_job"
```

查询此次 Job 保存的报告。新场地完成一次取消和一次 `10:00–11:00` 的重约后，预期 `reservation_count=1`、`total_reserved_seconds=3600`。

```bash
kubectl -n venue-booking exec -i database-0 -- sh -c \
  'exec psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -v job="$1" -v venue="$2"' \
  sh "$report_job" "$venue_id" <<'SQL'
SELECT r.job_name, r.start_date, r.end_date,
       t.venue_id, t.reservation_count, t.total_reserved_seconds
FROM venue_usage_reports r
CROSS JOIN LATERAL jsonb_to_recordset(r.venue_totals) AS t(
    venue_id bigint, reservation_count bigint, total_reserved_seconds bigint
)
WHERE r.job_name = :'job' AND t.venue_id = :'venue'::bigint;
SQL
```

### CronJob 自动触发

```bash
kubectl -n venue-booking get cronjob venue-usage-report-cron
```

刚部署时 `LAST SCHEDULE` 可以为空。若要现场展示控制器实际创建 Job，可预先在另一终端配置同一个 `KUBECONFIG`，执行下列脚本。它会准备独立测试数据并创建临时的每分钟 CronJob，等待自动触发后展示新 Job 的 `CronJob/<名称>` 所有者、`Complete` 状态和数据库统计。正式报告任务仍按原频率调度。

```bash
bash k8s/scripts/verify-venue-usage-report.sh
```

## 4. 预演与备用入口

- **镜像拉取失败**。先用 `kubectl -n venue-booking describe pod <Pod名>` 看 Events。若本地应用镜像未进入节点，检查 Docker 上下文与节点架构，再重新构建并导入。遇到多架构归档导入异常时，在终端 A 用下方命令保存对应架构的镜像再导入。[Docker 按平台保存镜像](https://docs.docker.com/reference/cli/docker/image/save/#save-a-specific-platform---platform)

  ```bash
  docker image save --platform "linux/$node_arch" -o "$demo_dir/images.tar" \
    cloud-native-lab1-api:1.0.0 cloud-native-lab1-frontend:1.0.0 \
    postgres:17-alpine busybox:1.36
  kind load image-archive --name venue-demo "$demo_dir/images.tar"
  ```

- **PVC 长时间 `Pending`**。看 `kubectl get storageclass` 和 `kubectl -n venue-booking describe pvc database-data-database-0`。有默认动态供给类时，`WaitForFirstConsumer` 会等待数据库 Pod 调度后再绑定。
- **页面可打开但表单 403**。用带 `--via-frontend` 的冒烟脚本复验。确认前端从当前模板构建并传递 `$http_host`，API Pod 从 `booking-config` 读取 `SERVER_FORWARD_HEADERS_STRATEGY=none`。若更换了转发端口，浏览器和脚本使用同一个新入口。
- **已有验收证据**。网络或集群临时不可用时，可打开仓库的 [双节点 kind 集成记录](lab2-integration-verification.txt) 和 [Lab 2 场地详情截图](screenshots/lab2/02-venue-detail.png)，说明这些是此前记录的结果。

### Lab 1 Compose 启动对照

使用根目录的 `compose.yaml`。如果没有 `.env`，先从模板创建并填写本地 `DB_PASSWORD`，然后启动三项服务。

```bash
test -f .env || cp .env.example .env
# 首次启动前，在 .env 中填写本地 DB_PASSWORD。
docker compose up -d --build
docker compose ps
```

按 `.env.example` 的默认端口访问 [Compose 前端](http://127.0.0.1:5173/)。如果配置了 `FRONTEND_PORT`，访问对应端口。结束时用 `docker compose down` 停止服务并保留命名卷。Lab 2 端口转发在终端 B 用 `Ctrl+C` 结束。需要清理本次专用 kind 集群时，`kind delete cluster --name venue-demo` 会一并清除其演示数据。
