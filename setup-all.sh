#!/bin/bash

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "======================================================================="
echo "  OVN-IC Multicluster UDN Setup - Complete Environment Configuration"
echo "======================================================================="
echo ""
echo "This script will:"
echo "  1. Create two OVN-IC Kind clusters (kind-west and kind-east)"
echo "  2. Create ClusterUserDefinedNetwork and test resources"
echo "  3. Configure VXLAN tunnels, VRF routing, and OVN routing"
echo "  4. Test inter-cluster pod-to-pod connectivity"
echo ""
echo "Prerequisites:"
echo "  - OVN-Kubernetes built with local image"
echo "  - Docker and Kind installed"
echo "  - kubectl installed"
echo "  - Minimum 4GB RAM available"
echo ""
read -p "Do you want to continue? (y/N) " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Setup cancelled"
    exit 0
fi

START_TIME=$(date +%s)

echo ""
echo "======================================================================="
echo "STEP 1/4: Creating OVN-IC Clusters"
echo "======================================================================="
./1-create-ic-clusters.sh
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to create clusters"
    exit 1
fi

echo ""
echo "======================================================================="
echo "STEP 2/4: Creating UDN Resources and Test Pods"
echo "======================================================================="
./2-create-udn-resources.sh
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to create UDN resources"
    exit 1
fi

echo ""
echo "======================================================================="
echo "STEP 3/4: Configuring Inter-Cluster Connectivity"
echo "======================================================================="
./3-configure-connectivity.sh
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to configure connectivity"
    exit 1
fi

echo ""
echo "======================================================================="
echo "STEP 4/4: Testing Connectivity"
echo "======================================================================="
./4-test-connectivity.sh
if [ $? -ne 0 ]; then
    echo "ERROR: Connectivity tests failed"
    echo ""
    echo "Troubleshooting tips:"
    echo "  - Check OVN router policies: ovn-nbctl lr-policy-list cluster_udn_blue_ovn_cluster_router"
    echo "  - Verify VXLAN tunnel: ping tunnel IPs (10.255.1.1 ↔ 10.255.1.2)"
    echo "  - Check policy-based routing: ip route show table 100; ip route show table 150"
    echo "  - See OVN-IC-UDN-MULTICLUSTER.md for detailed troubleshooting"
    exit 1
fi

END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))

echo ""
echo "======================================================================="
echo "  SETUP COMPLETED SUCCESSFULLY!"
echo "======================================================================="
echo ""
echo "Total time: ${DURATION} seconds"
echo ""
echo "Environment Details:"
echo "  West Cluster: kind-west"
echo "    - Kubeconfig: kubeconfig-west"
echo "    - UDN CIDR: 10.100.0.0/16"
echo "    - Test Pod: test-pod-west in namespace blue-ns"
echo ""
echo "  East Cluster: kind-east"
echo "    - Kubeconfig: kubeconfig-east"
echo "    - UDN CIDR: 10.101.0.0/16"
echo "    - Test Pod: test-pod-east in namespace blue-ns"
echo ""
echo "To access clusters:"
echo "  export KUBECONFIG=$SCRIPT_DIR/kubeconfig-west"
echo "  export KUBECONFIG=$SCRIPT_DIR/kubeconfig-east"
echo ""
echo "To cleanup:"
echo "  ./cleanup-all.sh"
echo ""
echo "For detailed information, see OVN-IC-UDN-MULTICLUSTER.md"
