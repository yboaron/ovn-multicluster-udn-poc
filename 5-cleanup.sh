#!/bin/bash

set -e

# Configuration
CLUSTER1_NAME="${CLUSTER1_NAME:-kind-west}"
CLUSTER2_NAME="${CLUSTER2_NAME:-kind-east}"
WORK_DIR="${WORK_DIR:-$(pwd)}"

echo "=========================================="
echo "Cleanup OVN-IC Multicluster Environment"
echo "=========================================="
echo "This will delete:"
echo "  - Kind cluster: $CLUSTER1_NAME"
echo "  - Kind cluster: $CLUSTER2_NAME"
echo "  - Kubeconfig files"
echo ""
read -p "Are you sure you want to continue? (y/N) " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Cleanup cancelled"
    exit 0
fi

echo ""
echo "Step 1: Deleting cluster $CLUSTER1_NAME..."
kind delete cluster --name $CLUSTER1_NAME || echo "Cluster $CLUSTER1_NAME not found or already deleted"

echo ""
echo "Step 2: Deleting cluster $CLUSTER2_NAME..."
kind delete cluster --name $CLUSTER2_NAME || echo "Cluster $CLUSTER2_NAME not found or already deleted"

echo ""
echo "Step 3: Removing kubeconfig files..."
rm -f "$WORK_DIR/kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')" || true
rm -f "$WORK_DIR/kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')" || true

echo ""
echo "=========================================="
echo "Cleanup completed successfully!"
echo "=========================================="
echo ""
echo "To recreate the environment, run:"
echo "  ./1-create-ic-clusters.sh"
echo "  ./2-create-udn-resources.sh"
echo "  ./3-configure-connectivity.sh"
echo "  ./4-test-connectivity.sh"
