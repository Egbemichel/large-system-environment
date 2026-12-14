# Demo

One command, about 17 minutes, no typing during the demo.

## Before the lecturer arrives

Start Docker Desktop and wait until it says "Engine running". The cluster starts with Docker.

## The command

In Git Bash, from the repository folder:

```bash
bash autoscale-lab/scripts/demo.sh
```

It opens two browser tabs, then runs five named tests of 2 minutes each, one after another:

| # | Test | What to point out |
|---|------|-------------------|
| 1 | Fixed 4 pods, steady 12 req/s | Enough capacity: low latency, nothing fails, no scaling needed |
| 2 | Fixed 4 pods, sudden spike to 36 req/s | Load outgrows the pods: latency climbs, requests fail, nothing reacts |
| 3 | HPA (CPU), sudden spike | Waits for CPU to rise, so new pods arrive late |
| 4 | KEDA (requests/s), sudden spike | Reads the request rate directly, so it scales earlier than HPA |
| 5 | Predictive, spike + 3 pods killed | Forecasts 20 s ahead, scales first, recovers from the kills |

- **Grafana tab** (no login): offered load, running pods and load per pod, refreshing every 5 s.
  This is what you explain while each test runs.
- **Argo CD tab** (no login, read-only): shows the cluster is managed from Git. Accept the
  self-signed certificate warning the first time.
- **Terminal**: the test name and what to look for, then a line every 5 s (time, traffic sent,
  pods ready/wanted, pod kills), the result of each test, and a summary table at the end.

The script prepares each test itself (fresh idle pods, then the policy) and puts everything back
when it ends or when you press Ctrl+C. Results are saved in `autoscale-lab/demo-results/`.

Options: `DEMO_TESTS="2 5"` runs only some tests; `DEMO_GAP=10` sets the pause between tests.

## The real results

The full experiment (16 configurations, 3 repeats each) is in `autoscale-lab/results/summary_table.md`
and the figures in `autoscale-lab/results/plots/`, and on the slides.

## If the cluster is gone

Rebuild it (about 10 minutes):

```bash
cd autoscale-lab
source scripts/env.sh
scripts/setup.sh -var enable_grafana=true -var enable_argocd=true
kc apply -f gitops/applications/
```

## After the demo

```bash
kind delete cluster --name autoscale-lab         # frees about 8 GB of memory
```
