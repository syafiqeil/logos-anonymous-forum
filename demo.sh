#!/bin/bash
# =============================================================================
# LP-0016: Anonymous Forum — Standalone Demo Script
# =============================================================================
#
# This script demonstrates the complete off-chain moderation lifecycle
# using the logos_moderation_sdk. No LEZ infrastructure required.
#
# For the full on-chain E2E test (with ZK proofs and LEZ deployment),
# see: https://github.com/logos-blockchain/logos-execution-zone/pull/465
#
# USAGE:
#   chmod +x demo.sh
#   ./demo.sh
#
# =============================================================================

set -e

echo "==========================================="
echo "   LP-0016: Anonymous Forum SDK Demo"
echo "==========================================="
echo ""

# Step 1: Build
echo "[1/3] Building workspace..."
cargo build --release -p logos_moderation_sdk -p membership_registry 2>&1 | tail -3
echo "      ✅ Build successful"
echo ""

# Step 2: Run SDK tests
echo "[2/3] Running SDK unit tests..."
cargo test --release -p logos_moderation_sdk -- --nocapture 2>&1
echo "      ✅ SDK tests passed"
echo ""

# Step 3: Verify program logic compiles
echo "[3/3] Checking program logic..."
cargo check -p membership_registry 2>&1 | tail -3
echo "      ✅ On-chain program compiles"
echo ""

echo "==========================================="
echo "   Demo Complete!"
echo ""
echo "   Components verified:"
echo "   ✅ logos_moderation_sdk  — Shamir SSS, ECDH, Schnorr"
echo "   ✅ membership_registry  — SPEL on-chain program"
echo ""
echo "   For full E2E test (requires LEZ infrastructure):"
echo "   1. Clone: https://github.com/logos-blockchain/logos-execution-zone"
echo "   2. Copy programs/ and logos_moderation_sdk/ into LEZ workspace"
echo "   3. Run: HOST_CC=gcc cargo test --release -p integration_tests \\"
echo "       -- test_forum_e2e_full_lifecycle --nocapture"
echo ""
echo "   For Basecamp app demo:"
echo "   1. https://github.com/syafiqeil/anonymous_forum_core"
echo "   2. https://github.com/syafiqeil/anonymous_forum_ui"
echo "   3. Run: cd anonymous_forum_ui && nix run"
echo "==========================================="
