# OVN Interconnect Multicluster UDN Connectivity

## Table of Contents
1. [Overview](#overview)
2. [Architecture](#architecture)
3. [Datapath Logic](#datapath-logic)
4. [Prerequisites](#prerequisites)
5. [Environment Setup](#environment-setup)
6. [Step-by-Step Configuration](#step-by-step-configuration)
7. [Testing Connectivity](#testing-connectivity)
8. [Troubleshooting](#troubleshooting)
9. [Cleanup](#cleanup)

## Overview

This document demonstrates how to establish pod-to-pod connectivity across two separate OVN Interconnect (OVN-IC) clusters using ClusterUserDefinedNetwork (CUDN) and VXLAN tunnels.

### What This POC Demonstrates

- **OVN-IC Mode**: Each worker node becomes a separate OVN zone with its own logical infrastructure
- **Primary UDN**: Cluster-wide User Defined Network with automatic VRF creation
- **VXLAN Tunneling**: Layer 2 overlay for inter-cluster traffic isolation
- **VRF Routing**: Linux kernel-based isolated routing tables per UDN
- **Policy-Based Routing**: Separate routing tables for inbound and outbound inter-cluster traffic
- **SNAT Exemptions**: Preserve source IPs for inter-cluster communication

### Key Difference from Non-IC Mode

In OVN-IC mode, each worker node is a separate zone. The critical configuration difference is the **OVN router policy with priority 1000** that reroutes inter-cluster traffic to the management port, which then forwards through VRF routing to the VXLAN tunnel.

## Architecture

### Component Overview

```
┌─────────────────────────────────────────────────────────────────────┐
│                         Cluster West                                │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Namespace: blue-ns                                           │  │
│  │ Pod: test-pod-west                                           │  │
│  │ UDN IP: 10.100.1.8/24 (ovn-udn1 interface)                  │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            │ OVN Logical Switch                     │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ OVN Cluster Router: cluster_udn_blue_ovn_cluster_router     │  │
│  │ - Static Route: 10.101.0.0/16 → 10.100.1.2                  │  │
│  │ - Router Policy (priority 1000): ip4.dst==10.101.0.0/16     │  │
│  │   reroute → 10.100.1.2 (Management Port IP)                 │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Management Port: ovn-k8s-mp1                                 │  │
│  │ IP: 10.100.1.2/24 (in VRF blue)                             │  │
│  │ Gateway: 10.100.1.1                                          │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            │ Policy-Based Routing                   │
│                            │ - Rule: from 10.100.0.0/16 to         │
│                            │   10.101.0.0/16 → table 100           │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ VXLAN Interface: vxlan-blue (in VRF blue)                   │  │
│  │ Tunnel IP: 10.255.1.1/30                                     │  │
│  │ VNI: 100, Port: 4800                                         │  │
│  │ FDB: 00:00:00:00:00:00 → 172.18.0.9 (East gateway)         │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            │ Docker Network (kind)                  │
│                            │ 172.18.0.6                             │
└────────────────────────────┼────────────────────────────────────────┘
                             │
                             │ VXLAN Tunnel (encapsulated traffic)
                             │
┌────────────────────────────┼────────────────────────────────────────┐
│                            │ 172.18.0.9                             │
│                            │ Docker Network (kind)                  │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ VXLAN Interface: vxlan-blue (in VRF blue)                   │  │
│  │ Tunnel IP: 10.255.1.2/30                                     │  │
│  │ VNI: 100, Port: 4800                                         │  │
│  │ FDB: 00:00:00:00:00:00 → 172.18.0.6 (West gateway)         │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            │ Policy-Based Routing                   │
│                            │ - Rule: from 10.101.0.0/16 to         │
│                            │   10.100.0.0/16 → table 150           │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Management Port: ovn-k8s-mp1                                 │  │
│  │ IP: 10.101.1.2/24 (in VRF blue)                             │  │
│  │ Gateway: 10.101.1.1                                          │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ OVN Cluster Router: cluster_udn_blue_ovn_cluster_router     │  │
│  │ - Static Route: 10.100.0.0/16 → 10.101.1.2                  │  │
│  │ - Router Policy (priority 1000): ip4.dst==10.100.0.0/16     │  │
│  │   reroute → 10.101.1.2 (Management Port IP)                 │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                            │                                        │
│                            │ OVN Logical Switch                     │
│                            ▼                                        │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Namespace: blue-ns                                           │  │
│  │ Pod: test-pod-east                                           │  │
│  │ UDN IP: 10.101.1.7/24 (ovn-udn1 interface)                  │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                         Cluster East                                │
└─────────────────────────────────────────────────────────────────────┘
```

### Network Parameters

| Component | West Cluster | East Cluster |
|-----------|--------------|--------------|
| Cluster Name | kind-west | kind-east |
| UDN CIDR | 10.100.0.0/16 | 10.101.0.0/16 |
| Pod IP | 10.100.1.8 | 10.101.1.7 |
| Management Port IP | 10.100.1.2 | 10.101.1.2 |
| OVN Gateway IP | 10.100.1.1 | 10.101.1.1 |
| Tunnel IP | 10.255.1.1 | 10.255.1.2 |
| Docker Gateway IP | 172.18.0.6 | 172.18.0.9 |
| VRF Name | blue | blue |
| UDN Name | blue | blue |

## Datapath Logic

### Outbound Traffic (West → East)

1. **Pod Sends Packet**
   - Source: 10.100.1.8 (West pod)
   - Destination: 10.101.1.7 (East pod)
   - Interface: ovn-udn1

2. **OVN Logical Switch**
   - Forwards to cluster router based on routing table

3. **OVN Cluster Router - CRITICAL STEP**
   - Matches router policy (priority 1000): `ip4.dst == 10.101.0.0/16`
   - **Reroutes to management port IP: 10.100.1.2**
   - Without this policy, traffic would not reach the management port correctly

4. **Management Port (ovn-k8s-mp1)**
   - Packet arrives at 10.100.1.2 in VRF blue
   - Enters Linux networking stack in isolated VRF

5. **VRF Routing - Policy-Based Routing**
   - IP rule matches: `from 10.100.0.0/16 to 10.101.0.0/16`
   - Selects routing table 100
   - Table 100 route: `10.101.0.0/16 via 10.255.1.2 dev vxlan-blue`

6. **VXLAN Encapsulation**
   - Inner packet: 10.100.1.8 → 10.101.1.7
   - VXLAN header: VNI 100, port 4800
   - Outer packet: 172.18.0.6 → 172.18.0.9 (Docker network)
   - FDB lookup: destination MAC → 172.18.0.9

7. **Physical Network**
   - Packet transmitted over Docker bridge network
   - Arrives at East gateway (172.18.0.9)

### Inbound Traffic on East Cluster

1. **VXLAN Decapsulation**
   - Outer packet received at 172.18.0.9
   - VXLAN header validated (VNI 100)
   - Inner packet extracted: 10.100.1.8 → 10.101.1.7
   - Delivered to vxlan-blue interface (10.255.1.2)

2. **VRF Routing - Policy-Based Routing**
   - IP rule matches: `from 10.100.0.0/16 to 10.101.0.0/16`
   - Selects routing table 150
   - Table 150 route: `10.101.0.0/16 via 10.101.1.1 dev ovn-k8s-mp1`

3. **Management Port**
   - Packet forwarded to OVN via ovn-k8s-mp1
   - Enters OVN logical space at gateway 10.101.1.1

4. **OVN Cluster Router**
   - Static route: `10.101.0.0/16` → local subnets
   - Forwards to appropriate logical switch

5. **OVN Logical Switch**
   - Delivers to pod's logical switch port

6. **Pod Receives Packet**
   - Arrives at ovn-udn1 interface: 10.101.1.7
   - Application processes packet

### Return Traffic (East → West)

The process is symmetrical with reversed source/destination IPs and routing table selection.

### Key Configuration Elements

#### 1. OVN Router Policy (Priority 1000) - MOST CRITICAL

```bash
ovn-nbctl lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
  'ip4.dst == 10.101.0.0/16' reroute 10.100.1.2
```

**Why this is critical**: Without this policy, OVN routing decisions may not correctly forward inter-cluster traffic to the management port. The static route alone is insufficient in OVN-IC mode.

#### 2. Static Routes

```bash
ovn-nbctl lr-route-add cluster_udn_blue_ovn_cluster_router \
  10.101.0.0/16 10.100.1.2
```

#### 3. Policy-Based Routing (Tables 100 and 150)

**Table 100** - Outbound to remote cluster:
```bash
ip route add 10.101.0.0/16 via 10.255.1.2 dev vxlan-blue table 100
ip rule add from 10.100.0.0/16 to 10.101.0.0/16 lookup 100 prio 500
```

**Table 150** - Inbound from remote cluster:
```bash
ip route add 10.100.0.0/16 via 10.100.1.1 dev ovn-k8s-mp1 table 150
ip rule add from 10.101.0.0/16 to 10.100.0.0/16 lookup 150 prio 501
```

#### 4. SNAT Exemptions

```bash
# Create Address Set for remote CIDR
ovn-nbctl create Address_Set name=blue_remote_cluster_cidr \
  addresses='10.101.0.0/16'

# Apply to all SNAT rules for this UDN
for SNAT_UUID in $(ovn-nbctl --bare --columns=_uuid find NAT \
  type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue); do
    ovn-nbctl set NAT "$SNAT_UUID" exempted_ext_ips="$ADDR_SET_UUID"
done
```

## Prerequisites

- OVN-Kubernetes source code
- OVN-Kubernetes built with local image: `make -C go-controller`
- Docker and Kind installed
- kubectl installed
- Minimum 4GB RAM available

## Environment Setup

### Quick Start

```bash
# Create both clusters and configure connectivity
./setup-all.sh

# Or step by step:
./1-create-ic-clusters.sh
./2-create-udn-resources.sh
./3-configure-connectivity.sh
./4-test-connectivity.sh

# Cleanup
./cleanup-all.sh
```

## Step-by-Step Configuration

### 1. Create OVN-IC Clusters

```bash
./1-create-ic-clusters.sh
```

This creates:
- **kind-west**: 1 control-plane + 2 worker nodes
- **kind-east**: 1 control-plane + 2 worker nodes
- Both with OVN-IC enabled (`-ic -mne -nse` flags)

Verify clusters:
```bash
export KUBECONFIG=kubeconfig-west
kubectl get nodes

export KUBECONFIG=kubeconfig-east
kubectl get nodes
```

### 2. Create UDN Resources

```bash
./2-create-udn-resources.sh
```

This creates in each cluster:

**ClusterUserDefinedNetwork**:
```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: blue
spec:
  namespaceSelector:
    matchLabels:
      udn: blue
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
        - cidr: 10.100.0.0/16  # or 10.101.0.0/16 for East
          hostSubnet: 24
      joinSubnets:
        - 100.65.0.0/16
```

**Namespace** (with primary UDN label at creation time):
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: blue-ns
  labels:
    udn: blue
    k8s.ovn.org/primary-user-defined-network: blue
```

**Test Pods**:
- West: `test-pod-west` on `kind-west-worker`
- East: `test-pod-east` on `kind-east-worker`

Verify UDN:
```bash
export KUBECONFIG=kubeconfig-west
kubectl get clusteruserdefinednetwork
kubectl get pods -n blue-ns -o wide
```

### 3. Configure Inter-Cluster Connectivity

```bash
./3-configure-connectivity.sh
```

This configures on both gateway nodes:

#### 3.1 VXLAN Tunnel Configuration

```bash
# Create VXLAN interface
ip link add vxlan-blue type vxlan id 100 dstport 4800 dev breth0 nolearning

# Add to VRF
ip link set vxlan-blue master blue
ip link set vxlan-blue up

# Assign tunnel IP
ip addr add 10.255.1.1/30 dev vxlan-blue  # or 10.255.1.2 for East

# Configure loose rp_filter
echo 2 > /proc/sys/net/ipv4/conf/vxlan-blue/rp_filter

# Add FDB entry for remote gateway
bridge fdb append 00:00:00:00:00:00 dev vxlan-blue dst 172.18.0.9  # East gateway IP
```

#### 3.2 VRF and Policy-Based Routing

**West Cluster**:
```bash
# Table 100: Outbound to East
ip route add 10.101.0.0/16 via 10.255.1.2 dev vxlan-blue table 100

# Table 150: Inbound from East
ip route add 10.100.0.0/16 via 10.100.1.1 dev ovn-k8s-mp1 table 150

# IP Rules
ip rule add from 10.100.0.0/16 to 10.101.0.0/16 lookup 100 prio 500
ip rule add from 10.101.0.0/16 to 10.100.0.0/16 lookup 150 prio 501

# VRF route for local CIDR
ip route add 10.100.0.0/16 via 10.100.1.1 dev ovn-k8s-mp1 vrf blue
```

**East Cluster**: Similar with reversed CIDRs

Verify VRF routing:
```bash
# On gateway node
export KUBECONFIG=kubeconfig-west
POD=$(kubectl get pod -n ovn-kubernetes -l app=ovnkube-node \
  --field-selector spec.nodeName=kind-west-worker -o jsonpath='{.items[0].metadata.name}')

kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip route show vrf blue

kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip route show table 100

kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip rule show
```

#### 3.3 OVN Logical Router Configuration

**West Cluster**:
```bash
# Static route to East
ovn-nbctl lr-route-add cluster_udn_blue_ovn_cluster_router \
  10.101.0.0/16 10.100.1.2

# Router policy (priority 1000) - CRITICAL!
ovn-nbctl lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
  'ip4.dst == 10.101.0.0/16' reroute 10.100.1.2
```

**East Cluster**: Similar with reversed CIDRs

Verify OVN routing:
```bash
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl lr-route-list cluster_udn_blue_ovn_cluster_router

kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl lr-policy-list cluster_udn_blue_ovn_cluster_router
```

#### 3.4 SNAT Exemptions

**West Cluster**:
```bash
# Create Address Set
ovn-nbctl create Address_Set name=blue_remote_cluster_cidr \
  addresses='10.101.0.0/16'

# Get UUID
ADDR_SET_UUID=$(ovn-nbctl --bare --columns=_uuid find Address_Set \
  name=blue_remote_cluster_cidr)

# Apply to SNAT rules
for SNAT_UUID in $(ovn-nbctl --bare --columns=_uuid find NAT \
  type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue); do
    ovn-nbctl set NAT "$SNAT_UUID" exempted_ext_ips="$ADDR_SET_UUID"
done
```

**East Cluster**: Similar with West CIDR

Verify SNAT exemptions:
```bash
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue
```

### 4. Verify VXLAN Tunnel

Test tunnel endpoints:
```bash
export KUBECONFIG=kubeconfig-west
POD=$(kubectl get pod -n ovn-kubernetes -l app=ovnkube-node \
  --field-selector spec.nodeName=kind-west-worker -o jsonpath='{.items[0].metadata.name}')

# Ping East tunnel IP
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ping -c 3 10.255.1.2
```

## Testing Connectivity

### Run Automated Tests

```bash
./4-test-connectivity.sh
```

### Manual Testing

#### Get Pod IPs

```bash
# West pod
export KUBECONFIG=kubeconfig-west
kubectl exec -n blue-ns test-pod-west -- ip addr show ovn-udn1

# East pod
export KUBECONFIG=kubeconfig-east
kubectl exec -n blue-ns test-pod-east -- ip addr show ovn-udn1
```

#### Test Ping Connectivity

```bash
# West → East
export KUBECONFIG=kubeconfig-west
kubectl exec -n blue-ns test-pod-west -- ping -c 5 10.101.1.7

# East → West
export KUBECONFIG=kubeconfig-east
kubectl exec -n blue-ns test-pod-east -- ping -c 5 10.100.1.8
```

Expected output: **0% packet loss**

#### Test Application Connectivity

```bash
# Start HTTP server on East
export KUBECONFIG=kubeconfig-east
kubectl exec -n blue-ns test-pod-east -- \
  nohup agnhost netexec --http-port=8080 &

# Test from West
export KUBECONFIG=kubeconfig-west
kubectl exec -n blue-ns test-pod-west -- \
  wget -q -O- http://10.101.1.7:8080/hostname
```

## Troubleshooting

### Connectivity Fails

#### 1. Check VXLAN Tunnel

```bash
# Verify tunnel interface exists
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip link show vxlan-blue

# Verify tunnel IP
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip addr show vxlan-blue

# Test tunnel connectivity
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ping -c 3 10.255.1.2
```

#### 2. Verify OVN Router Policy (Most Common Issue)

```bash
# Check if priority 1000 policy exists
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl lr-policy-list cluster_udn_blue_ovn_cluster_router | grep "1000"
```

If missing, add it:
```bash
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
    'ip4.dst == 10.101.0.0/16' reroute 10.100.1.2
```

#### 3. Check Policy-Based Routing

```bash
# Verify routing tables exist
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip route show table 100

kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip route show table 150

# Verify IP rules
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ip rule show | grep -E "(500|501)"
```

#### 4. Verify SNAT Exemptions

```bash
# Check exemptions are configured
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  ovn-nbctl find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue | \
  grep exempted_ext_ips
```

#### 5. Trace Packet Flow

```bash
# On West gateway, capture VXLAN traffic
kubectl exec -n ovn-kubernetes $POD -c ovnkube-controller -- \
  tcpdump -i vxlan-blue -n icmp

# In another terminal, ping from West pod to East pod
export KUBECONFIG=kubeconfig-west
kubectl exec -n blue-ns test-pod-west -- ping 10.101.1.7
```

### Common Issues and Fixes

| Issue | Symptom | Fix |
|-------|---------|-----|
| No OVN router policy | Ping fails, no packets on VXLAN | Add priority 1000 policy |
| SNAT not exempted | Ping works but wrong source IP | Configure SNAT exemptions |
| Missing IP rules | Packets don't reach VXLAN | Add ip rules for tables 100/150 |
| VXLAN tunnel down | Tunnel IPs not pingable | Check FDB entries and gateway IPs |
| Wrong management port IP | Policy reroutes to wrong IP | Verify MP IP matches policy |

## Cleanup

### Automated Cleanup

```bash
./cleanup-all.sh
```

### Manual Cleanup

```bash
# Delete Kind clusters
kind delete cluster --name kind-west
kind delete cluster --name kind-east

# Remove kubeconfig files
rm -f kubeconfig-west kubeconfig-east
```

## References

- [OVN Interconnection](https://docs.ovn.org/en/latest/tutorials/ovn-interconnection.html)
- [Submariner OVN-IC Design](https://github.com/submariner-io/enhancements/blob/devel/submariner/OVN-Interconnect.md)
- [OVN-Kubernetes User Defined Networks](https://github.com/ovn-org/ovn-kubernetes/blob/master/docs/user-defined-networks.md)
