# OVN Interconnect Multicluster UDN Connectivity

Proof of Concept for establishing pod-to-pod connectivity across two separate OVN Interconnect (OVN-IC) clusters using ClusterUserDefinedNetwork (CUDN) and VXLAN tunnels.

## Quick Start

```bash
# One-command setup (creates clusters, configures networking, tests connectivity)
./setup-all.sh

# Cleanup
./cleanup-all.sh
```

## What This Creates

- Two OVN-IC Kind clusters (kind-west, kind-east) with 2 workers each
- User Defined Network "blue" in both clusters (configurable type)
  - **ClusterUserDefinedNetwork (Primary)** - default
  - **UserDefinedNetwork (Secondary)** - alternative mode
  - West: 10.100.0.0/16
  - East: 10.101.0.0/16
- VXLAN tunnels between gateway nodes (VNI 100)
- VRF-isolated routing with policy-based routing
- Test pods with bidirectional connectivity

## UDN Types Supported

### ClusterUserDefinedNetwork (Primary) - Default

```bash
export UDN_TYPE=cluster  # or omit (default)
./setup-all.sh
```

- Cluster-scoped resource
- Replaces default network (pod gets single interface: `ovn-udn1`)
- VRF automatically created with UDN name
- Namespace needs label: `k8s.ovn.org/primary-user-defined-network: blue`

### UserDefinedNetwork (Secondary)

```bash
export UDN_TYPE=namespace
./setup-all.sh
```

- Namespace-scoped resource
- Additional network interface (pod gets: `eth0` + `net1`)
- Pod needs annotation: `k8s.v1.cni.cncf.io/networks: blue`
- VRF automatically created with UDN name
- Works alongside default network

## Step-by-Step Setup

```bash
# 1. Create OVN-IC clusters
./1-create-ic-clusters.sh

# 2. Create UDN resources and test pods
./2-create-udn-resources.sh

# 3. Configure VXLAN, VRF routing, and OVN routing
./3-configure-connectivity.sh

# 4. Test connectivity
./4-test-connectivity.sh
```

## Prerequisites

- OVN-Kubernetes source with local image built
- Docker and Kind installed
- kubectl installed
- Minimum 4GB RAM available

## Documentation

See **[OVN-IC-UDN-MULTICLUSTER.md](OVN-IC-UDN-MULTICLUSTER.md)** for:

- Complete architecture diagrams
- Detailed datapath logic explanation
- Step-by-step configuration with verification commands
- Troubleshooting guide
- Common issues and solutions

## Key Technical Points

### Critical Configuration

The most important configuration element for OVN-IC mode is the **OVN router policy with priority 1000**:

```bash
ovn-nbctl lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
  'ip4.dst == 10.101.0.0/16' reroute 10.100.1.2
```

Without this policy, inter-cluster traffic will not be correctly routed to the management port, and connectivity will fail.

### Datapath Flow

```
Pod → OVN Router (policy reroute) → Management Port (VRF) → 
VXLAN Tunnel → Remote Management Port → Remote OVN Router → Remote Pod
```

### Components

- **OVN Cluster Router**: Routes traffic with priority 1000 policy
- **Management Port**: Bridge between OVN and Linux (in VRF)
- **VRF**: Isolated routing table per UDN
- **VXLAN Tunnel**: Layer 2 overlay between clusters
- **Policy-Based Routing**: Tables 100 (outbound) and 150 (inbound)

## Configuration Options

All scripts support environment variable configuration:

```bash
# Cluster configuration
export CLUSTER1_NAME="kind-west"
export CLUSTER2_NAME="kind-east"

# UDN configuration
export UDN_TYPE="cluster"           # "cluster" for CUDN (Primary), "namespace" for UDN (Secondary)
export UDN_NAME="blue"
export CLUSTER1_CIDR="10.100.0.0/16"
export CLUSTER2_CIDR="10.101.0.0/16"

# VXLAN configuration
export VNI="100"
export VXLAN_PORT="4800"

# Other
export NAMESPACE="blue-ns"
```

### UDN Type Configuration Details

| Parameter | CUDN (Primary) | UDN (Secondary) |
|-----------|----------------|-----------------|
| UDN_TYPE | `cluster` (default) | `namespace` |
| Resource Scope | Cluster-wide | Namespace-scoped |
| Pod Interface | `ovn-udn1` | `net1` |
| Pod Annotation | Not needed | `k8s.v1.cni.cncf.io/networks: blue` |
| Namespace Label | `k8s.ovn.org/primary-user-defined-network: blue` | Not needed |
| Network Role | Primary (replaces default) | Secondary (additional) |

## Testing

After setup completes, you should see:

```
✓ Cluster 1 → Cluster 2: PASS
✓ Cluster 2 → Cluster 1: PASS
✓ Bidirectional connectivity: WORKING
```

Manual verification:

```bash
# West → East
export KUBECONFIG=kubeconfig-west
kubectl exec -n blue-ns test-pod-west -- ping -c 3 10.101.1.7

# East → West
export KUBECONFIG=kubeconfig-east
kubectl exec -n blue-ns test-pod-east -- ping -c 3 10.100.1.8
```

## Troubleshooting

Most common issues:

1. **No connectivity**: Check router policy exists with priority 1000
2. **VXLAN tunnel down**: Verify tunnel endpoints (10.255.1.1 ↔ 10.255.1.2) are pingable
3. **Wrong source IP**: Check SNAT exemptions are configured
4. **Packets not forwarded**: Verify policy-based routing tables 100 and 150

See [OVN-IC-UDN-MULTICLUSTER.md](OVN-IC-UDN-MULTICLUSTER.md#troubleshooting) for detailed troubleshooting.

## File Structure

```
.
├── README.md                      # This file
├── OVN-IC-UDN-MULTICLUSTER.md    # Complete technical documentation
├── setup-all.sh                   # Master setup script
├── cleanup-all.sh                 # Master cleanup script
├── 1-create-ic-clusters.sh        # Create OVN-IC Kind clusters
├── 2-create-udn-resources.sh      # Create UDN and test pods
├── 3-configure-connectivity.sh    # Configure networking
├── 4-test-connectivity.sh         # Test connectivity
└── .gitignore                     # Git ignore rules
```

## References

- [OVN Interconnection](https://docs.ovn.org/en/latest/tutorials/ovn-interconnection.html)
- [Submariner OVN-IC Design](https://github.com/submariner-io/enhancements/blob/devel/submariner/OVN-Interconnect.md)
- [OVN-Kubernetes UDN Documentation](https://github.com/ovn-org/ovn-kubernetes/blob/master/docs/user-defined-networks.md)
- [Reference VXLAN UDN POC](https://github.com/aswinsuryan/vxlan-udn-poc)

## License

This is a proof of concept for testing OVN-IC multicluster connectivity with User Defined Networks.
