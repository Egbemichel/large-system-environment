# Demo script

About 15 to 20 minutes. Run everything in **Git Bash** from the `autoscale-lab` folder.
Keep three terminals open: **T1** for commands, **T2** to watch pods, **T3** for the Argo CD port-forward.

## 0. Before the lecturer arrives

Start Docker Desktop and wait until it says "Engine running". The kind cluster restarts with Docker.

```bash
cd autoscale-lab
source scripts/env.sh          # adds kind, k6, terraform to PATH and defines kc (kubectl for this cluster)
kc get nodes                   # 3 nodes, all Ready
```

If the cluster is gone (for example after `kind delete cluster`), rebuild it (about 10 minutes):

```bash
scripts/setup.sh -var enable_grafana=true -var enable_argocd=true
kc apply -f gitops/applications/
```

Open these in the browser in advance:

- Grafana: http://localhost:3000 (user `admin`, password `autoscale`), Dashboards → Autoscale Lab → Autoscale Lab
- Argo CD: start the port-forward in **T3** first (step 4), then https://localhost:8080

## 1. The cluster

```bash
kc get nodes                   # one control plane, two workers, all on this laptop
kc get pods -A                 # workload, Prometheus, Grafana, KEDA, metrics-server, Argo CD
```

Say: Terraform built all of this from `infra/terraform` with one command.

## 2. The app under test

```bash
curl http://localhost:30080/health
curl "http://localhost:30080/work?ms=100"       # burns 100 ms of CPU, says which pod answered
curl -s http://localhost:30080/metrics | head   # what Prometheus reads
```

Say: it has no UI on purpose; it is a test target. Each request costs a fixed 100 ms of CPU.

## 3. Live autoscaling with KEDA (the main moment)

In **T2**, watch the pods:

```bash
source scripts/env.sh
kc get deploy workload -w
```

In **T1**, send the spike (about 4.5 minutes):

```bash
kc get scaledobject,hpa                          # KEDA policy active, 2 pods
k6 run -e PATTERN=spike load/k6-scenarios.js
```

Point at the Grafana dashboard while it runs: offered load jumps to 36 req/s, running pods climb
from 2 towards 12, load per pod comes back down to the 3 req/s target line.

k6 will report around 85% failed requests. That is expected and matches the report (85.7% for KEDA
on the spike): KEDA needs about 2 minutes to reach 12 pods, and requests that arrive before then
time out. This is the point of the project: the predictive controller lost under 6% on the same test.

Optional, during the spike, kill pods in a fourth terminal and watch Kubernetes replace them:

```bash
source scripts/env.sh
scripts/chaos.sh 0 1 3 20      # now, 1 pod each time, 3 times, 20 s apart
```

## 4. GitOps: change the policy with a Git commit

In **T3**:

```bash
source scripts/env.sh
kc -n argocd port-forward svc/argocd-server 8080:443
```

In **T1**, get the Argo CD password, then log in at https://localhost:8080 as `admin`:

```bash
kc -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

Show the two applications (`workload`, `scaling-policy`), both Synced. Then switch the policy:

```bash
kc get scaledobject,hpa                          # now: KEDA
scripts/gitops-switch.sh hpa                     # copies the HPA manifest, commits, pushes to GitHub
kc -n argocd annotate application scaling-policy argocd.argoproj.io/refresh=hard --overwrite
kc get scaledobject,hpa                          # after a few seconds: KEDA gone, workload-hpa present
```

In the Argo CD UI the `scaling-policy` app shows the new commit. Switch back afterwards:

```bash
scripts/gitops-switch.sh keda
kc -n argocd annotate application scaling-policy argocd.argoproj.io/refresh=hard --overwrite
```

Without the refresh command Argo CD still picks up the commit, but only on its 3-minute poll.

## 5. A full measured experiment (optional, about 7 minutes)

The experiment script installs and removes policies itself, so pause Argo CD first or it will
put its own policy back in the middle of the run:

```bash
for a in scaling-policy workload; do kc -n argocd patch application $a --type merge -p '{"spec":{"syncPolicy":null}}'; done

OUT_ROOT=demo-results scripts/run_experiment.sh predictive spike chaos
python analysis/analyze.py demo-results
cat demo-results/summary_table.md
```

The figure is in `demo-results/plots/runs/`. Writing to `demo-results` keeps the real 48 runs in
`results/` untouched. Afterwards remove the predictor (it would keep scaling the app) and turn Argo CD back on:

```bash
kc delete -f k8s/policies/predictive.yaml --ignore-not-found
kc apply -f gitops/applications/
```

## 6. The real results

```bash
cat results/summary_table.md                     # all 16 configurations, 3 repeats each
```

Open `results/plots/timeline_spike.png`, `errors.png` and `cost.png`, or go to the slides.

## After the demo

```bash
kind delete cluster --name autoscale-lab         # frees about 8 GB of memory
```
