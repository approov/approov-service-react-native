#!/bin/bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# Worker-backed mini-sdk suite: exercises real protected/unprotected request
# flows, pinning, substitution, the swizzled NSURLSession task paths, and
# service-layer contract tests.
bash "$REPO_ROOT/tests/ios/run_mini_sdk_native_tests.sh"

# The same mini-sdk, linked with the real Swift bridge instead of the bridge stub.
# This run checks the Objective-C service with the real PolicyMutator, standard
# decisions and default message signer.
bash "$REPO_ROOT/tests/ios/run_mini_sdk_real_bridge_tests.sh"

bash "$REPO_ROOT/tests/ios/run_message_signing_tests.sh"

# Swift PolicyMutator suite: exercises the per-status proceed/forward/block
# bitmask policy, the sign/unsigned request handling, and the bridge helpers
# (setPolicyMutator / resetToDefault) added for setServiceMutatorType parity.
bash "$REPO_ROOT/tests/ios/run_policy_mutator_tests.sh"

# Real-SDK typecheck: every suite above compiles Swift against ApproovStub.swift,
# so none of them can catch an ApproovTokenFetchStatus case name that does not
# exist in the shipping SDK. This gate compiles the same sources against the real
# Approov module instead. It runs last because it may need to download the SDK.
bash "$REPO_ROOT/tests/ios/run_real_sdk_typecheck.sh"
