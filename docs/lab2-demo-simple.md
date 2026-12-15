# Lab 2 Kubernetes 演示命令链路

> 环境已搭好：双节点 kind 集群 `venue-demo`，kubeconfig 在 `~/.kube/venue-demo-config`。
> 全程用两个终端：**终端 A** 开机和端口转发，**终端 B** 跑演示命令。

## 终端 A：开机 → 就绪 → 端口转发

```bash
# 1. 启动 Docker Desktop（已经启动就跳过这两行）
open -a Docker
until docker info >/dev/null 2>&1; do sleep 2; done

# 2. 启动 kind 双节点
docker start venue-demo-control-plane venue-demo-worker

# 3. 指向演示集群
export KUBECONFIG="$HOME/.kube/venue-demo-config"
kubectl config current-context          # 必须输出 kind-venue-demo

# 4. 等节点和负载就绪（约 30~60 秒）
kubectl wait --for=condition=Ready nodes --all --timeout=180s
kubectl -n venue-booking rollout status \
  deploy/api deploy/frontend sts/database ds/node-api-healthcheck --timeout=180s

# 5. 浏览器入口；这条会一直占着终端，演示期间不要关
kubectl -n venue-booking port-forward --address 127.0.0.1 svc/frontend 31080:80
```

浏览器打开 <http://127.0.0.1:31080>。

## 终端 B：演示命令

```bash
cd "$HOME/Desktop/course work/cloud-native"
export KUBECONFIG="$HOME/.kube/venue-demo-config"
```

### 1. 工作负载总览

```bash
kubectl -n venue-booking get deploy,sts,ds,cronjob,job -o wide
```

- `deploy/api`、`deploy/frontend` 都是 `2/2`：无状态服务，多副本
- `sts/database` `1/1`：有状态数据库，固定 Pod 名 + PVC
- `ds/node-api-healthcheck` `2/2`：每个节点一个巡检 Pod
- `cronjob/venue-usage-report-cron`：每天 02:00 自动统计
- `job/*`：一次性报告任务

### 2. 浏览器流程（约 1 分钟）

1. 「新建场地」，填唯一名称，保留 `08:00–22:00`，状态「开放」
2. 点「预约」，选明天 `10:00–11:00`，提交成功
3. 同一时段再提交一次，显示「预约时间冲突」
4. 在预约记录里取消原预约
5. 同一时段重新预约，成功

记住这次预约的**日期**，下一步要用。

### 3. DaemonSet：每个节点一个巡检 Pod

```bash
kubectl -n venue-booking get pods -l app=node-api-healthcheck -o wide
kubectl -n venue-booking logs -l app=node-api-healthcheck --prefix --tail=1
```

预期：两个 Pod 分别在 `venue-demo-control-plane` 和 `venue-demo-worker`，日志都有 `status=UP`。

### 4. Job：手动执行一次报告

把 `2026-11-30` 换成浏览器里预约的日期：

```bash
report_job="venue-usage-live-$(date +%s)"
bash k8s/scripts/run-venue-usage-report.sh "$report_job" 2026-11-30 2026-11-30
kubectl -n venue-booking wait --for=condition=Complete "job/$report_job" --timeout=120s
kubectl -n venue-booking get job "$report_job"
kubectl -n venue-booking logs "job/$report_job"
```

预期：`COMPLETIONS 1/1`，日志以 `status=succeeded` 结尾。

### 5. CronJob：自动创建 Job（约 1 分钟）

正式调度是每天 02:00，不会当场触发。下面这段会临时改成每分钟、等到新 Job、自动恢复调度，再展示结果：

```bash
# 记录现有 Job，临时改为每分钟
before=$(kubectl -n venue-booking get jobs -o name | sort)
kubectl -n venue-booking patch cronjob venue-usage-report-cron --type=merge \
  -p '{"spec":{"schedule":"* * * * *"}}'

# 等新 Job 出现（最多 90 秒）
new_job=""
for i in $(seq 1 45); do
  new_job=$(comm -13 <(printf '%s\n' "$before") \
    <(kubectl -n venue-booking get jobs -o name | sort) | head -1)
  [ -n "$new_job" ] && break
  sleep 2
done

# 无论是否等到，立即恢复每天 02:00
kubectl -n venue-booking patch cronjob venue-usage-report-cron --type=merge \
  -p '{"spec":{"schedule":"0 2 * * *"}}'

# 展示自动创建的 Job
if [ -n "$new_job" ]; then
  new_job="${new_job#job.batch/}"
  kubectl -n venue-booking wait --for=condition=Complete "job/$new_job" --timeout=120s
  kubectl -n venue-booking get job "$new_job"
  kubectl -n venue-booking get job "$new_job" \
    -o jsonpath='owner={.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}{"\n"}'
  kubectl -n venue-booking logs "job/$new_job"
else
  echo "90 秒内没有新 Job，调度已恢复；执行 kubectl -n venue-booking get cronjob 检查"
fi
```

预期：`owner=CronJob/venue-usage-report-cron`，日志以 `status=succeeded` 结尾。

## 收尾

```bash
# 终端 A 按 Ctrl+C 结束端口转发，然后：
docker stop venue-demo-control-plane venue-demo-worker
```

## 排错三条

- `i/o timeout`：这个终端没带 `KUBECONFIG`，先跑 `kubectl config current-context`，应输出 `kind-venue-demo`。
- 刚开机 Pod 显示 `0/1 Running`：就绪探针还没通过，等约 1 分钟会自己恢复。
- 确认 CronJob 调度已恢复：`kubectl -n venue-booking get cronjob` 应显示 `0 2 * * *`。
