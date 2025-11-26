#!/bin/bash

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "======================================================================="
echo "  OVN-IC Multicluster UDN Cleanup"
echo "======================================================================="
echo ""
echo "This script will delete:"
echo "  - Kind cluster: kind-west"
echo "  - Kind cluster: kind-east"
echo "  - Kubeconfig files: kubeconfig-west, kubeconfig-east"
echo ""
echo "WARNING: This cannot be undone!"
echo ""
read -p "Are you sure you want to continue? (y/N) " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Cleanup cancelled"
    exit 0
fi

echo ""
echo "Starting cleanup..."
echo ""

# Check if clusters exist and delete
if kind get clusters 2>/dev/null | grep -q "^kind-west$"; then
    echo "Deleting cluster kind-west..."
    kind delete cluster --name kind-west
    echo "✓ Cluster kind-west deleted"
else
    echo "• Cluster kind-west not found (already deleted or never created)"
fi

echo ""

if kind get clusters 2>/dev/null | grep -q "^kind-east$"; then
    echo "Deleting cluster kind-east..."
    kind delete cluster --name kind-east
    echo "✓ Cluster kind-east deleted"
else
    echo "• Cluster kind-east not found (already deleted or never created)"
fi

echo ""
echo "Removing kubeconfig files..."
if [ -f "$SCRIPT_DIR/kubeconfig-west" ]; then
    rm -f "$SCRIPT_DIR/kubeconfig-west"
    echo "✓ Removed kubeconfig-west"
else
    echo "• kubeconfig-west not found"
fi

if [ -f "$SCRIPT_DIR/kubeconfig-east" ]; then
    rm -f "$SCRIPT_DIR/kubeconfig-east"
    echo "✓ Removed kubeconfig-east"
else
    echo "• kubeconfig-east not found"
fi

echo ""
echo "======================================================================="
echo "  CLEANUP COMPLETED"
echo "======================================================================="
echo ""
echo "To recreate the environment, run:"
echo "  ./setup-all.sh"
echo ""
echo "Or step by step:"
echo "  ./1-create-ic-clusters.sh"
echo "  ./2-create-udn-resources.sh"
echo "  ./3-configure-connectivity.sh"
echo "  ./4-test-connectivity.sh"
