#!/bin/bash
set -e

echo "=== Configuring k3s containerd for NVIDIA runtime ==="
echo "=== K3s v1.32+ auto-detects nvidia-container-runtime — no manual config needed ==="

mkdir -p /var/lib/rancher/k3s/agent/etc/containerd/

# Remove stale broken templates — k3s v1.32 auto-adds the nvidia runtime block
# when it finds /usr/bin/nvidia-container-runtime. Any manual template that also
# adds the nvidia block causes "table nvidia already exists" TOML parse error.
rm -f /var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl
rm -f /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.tmpl

echo "Removed stale config templates. Restarting k3s (auto-detection will pick up nvidia)..."
systemctl restart k3s

echo "Waiting for k3s to come back (45s)..."
sleep 45

echo "=== Checking containerd config for nvidia ==="
if grep -i nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml; then
  echo "✅ NVIDIA runtime present in auto-generated config.toml"
else
  echo "❌ NVIDIA not found in config.toml"
fi

echo ""
echo "=== Checking GPU in k3s node capacity ==="
NODE="${NODE:-$(hostname)}"
/usr/local/bin/kubectl describe node "$NODE" | grep -A15 "Capacity:"
