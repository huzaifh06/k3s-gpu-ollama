# Ollama on a 4GB Laptop GPU in k3s v1.32

```mermaid
block-beta
  columns 3
  client["Browser / curl<br/>(Tailscale or LAN)"]:3
  space:3
  svc["Service: LoadBalancer :11434<br/>(k3s ServiceLB)"]:3
  space:3
  pod["Ollama pod<br/>runtimeClassName: nvidia<br/>limits nvidia.com/gpu: 1"]:2
  pv[("PV/PVC<br/>model weights")]:1
  space:3
  dp["NVIDIA device plugin<br/>advertises nvidia.com/gpu"]:1
  ctrd["k3s containerd 2.0<br/>auto-detected nvidia runtime"]:2
  space:3
  tk["NVIDIA Container Toolkit<br/>nvidia-container-runtime"]:3
  space:3
  drv["NVIDIA driver 570 + MOK (Secure Boot)"]:3
  space:3
  gpu["GTX 1650 Ti Mobile — 4GB VRAM"]:3

  client --> svc
  svc --> pod
  pod --> pv
  pod --> ctrd
  dp --> ctrd
  ctrd --> tk
  tk --> drv
  drv --> gpu
```

Running a GPU-backed LLM on a single-node k3s cluster. Tested on k3s v1.32.4+k3s1 (containerd 2.0.4), driver 570.133, NVIDIA Container Toolkit 1.19.0, device plugin v0.17.0.

## Files

| File | Purpose |
|---|---|
| `ollama.yaml` | Namespace, PV/PVC, LoadBalancer Service and Deployment for Ollama |
| `k3s-nvidia-runtime.sh` | Removes stale containerd templates, restarts k3s, verifies the GPU is advertised |
| `llm-inspector.html` | Single-page tool that streams tokens from Ollama with timing and per-token confidence |

## Setup, layer by layer

### 1. Driver

```bash
sudo apt install nvidia-driver-570
sudo mokutil --import /var/lib/shim-signed/mok/MOK.der   # only with Secure Boot on
sudo reboot                                               # choose "Enroll MOK" in the blue UEFI screen
nvidia-smi
```

With Secure Boot enabled, the kernel refuses to load the DKMS-built module until its signing key (MOK) is enrolled.

### 2. Container toolkit

Install `nvidia-container-toolkit` from NVIDIA's apt repo and confirm `which nvidia-container-runtime` returns `/usr/bin/nvidia-container-runtime`.

Do **not** run `nvidia-ctk runtime configure --runtime=containerd`. It edits the system `/etc/containerd/config.toml`, not the containerd embedded in k3s.

### 3. k3s runtime

k3s detects `nvidia-container-runtime` on startup and adds the runtime to its generated containerd config. The `nvidia` RuntimeClass ships with k3s. No template is needed.

```bash
sudo journalctl -u k3s | grep "Found nvidia container runtime"
sudo grep -i nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml
```

Pitfalls from older guides:

- A `config.toml.tmpl` that also adds the nvidia block crashes k3s with `toml: table nvidia already exists`.
- A template without `{{ template "base" . }}` replaces the whole base config, wiping CNI, and the node goes `NotReady`.
- k3s v1.31.6+ / v1.32.2+ ship containerd 2.0, which uses `config-v3.toml.tmpl` and the plugin path `io.containerd.cri.v1.runtime`; containerd 1.7 used `config.toml.tmpl` and `io.containerd.grpc.v1.cri`.

If you already added a template, `sudo bash k3s-nvidia-runtime.sh` removes it and verifies the result.

### 4. Device plugin

```bash
kubectl apply -f https://raw.githubusercontent.com/NVIDIA/k8s-device-plugin/v0.17.0/deployments/static/nvidia-device-plugin.yml
kubectl patch daemonset nvidia-device-plugin-daemonset -n kube-system --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/runtimeClassName","value":"nvidia"}]'
kubectl describe node <NODE_NAME> | grep nvidia.com/gpu
```

The upstream manifest has no `runtimeClassName`, so the plugin runs under plain `runc`, cannot see the GPU, and logs `No devices found. Waiting indefinitely.`

### 5. Ollama

Edit `<NODE_NAME>` and `<MODELS_PATH>` in `ollama.yaml`, then:

```bash
kubectl apply -f ollama.yaml
kubectl exec -n ollama deploy/ollama -- ollama pull llama3.2:1b
kubectl logs -n ollama deploy/ollama | grep "inference compute"
curl http://<NODE_IP>:11434/
```

A GPU pod needs both `runtimeClassName: nvidia` and the `nvidia.com/gpu: 1` limit. The manifest also uses:

- `strategy: Recreate`, because with one GPU a rolling update leaves the new pod `Pending`.
- A `LoadBalancer` Service, because `kubectl port-forward` dies on every pod restart.
- `OLLAMA_ORIGINS`, because browser clients are otherwise blocked by CORS.

To free VRAM, run `kubectl scale deploy/ollama -n ollama --replicas=0`.

### Inspector

```bash
python3 -m http.server 8888
# open http://localhost:8888/llm-inspector.html?ollama=http://<NODE_IP>:11434
```

## What fits in 4GB VRAM

Ollama sees 3.6 GiB of the 4 GB. Measured on a GTX 1650 Ti with Ollama 0.40.18, warm runs:

| Model | Context | Size | Placement | Generation |
|---|---|---|---|---|
| Llama 3.2 1B | 4,096 | 1.5 GB | 100% GPU | 23 tokens/s |
| Llama 3.2 3B | 4,096 | 2.6 GB | 100% GPU | 13 tokens/s |
| Llama 3.2 3B | 8,192 | 2.9 GB | 89% GPU | 8–9 tokens/s |

Longer contexts push part of the model to the CPU; check `ollama ps`. 7–8B models need about 5 GB and run mostly on the CPU. The first request after a pod start takes 20–35 s to load the model into VRAM.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `nvidia-smi`: couldn't communicate with the NVIDIA driver | Enroll the MOK and reboot; after a kernel upgrade run `sudo dkms autoinstall` |
| k3s won't start, `table nvidia already exists` | Remove `config.toml.tmpl` / `config-v3.toml.tmpl` and restart k3s |
| Node `NotReady`, `cni plugin not initialized` | Same: the template is missing `{{ template "base" . }}` |
| Device plugin: `No devices found` | Add `runtimeClassName: nvidia` to the DaemonSet |
| Ollama pod `Pending`, `Insufficient nvidia.com/gpu` | Another pod holds the GPU; use `Recreate` and scale other GPU pods down |
| Ollama logs `inference compute ... library=cpu` | Pod is missing `runtimeClassName` or the `nvidia.com/gpu` limit |
| Browser gets CORS errors | Set `OLLAMA_ORIGINS` |
