#!/usr/bin/env bash
# Contract -> source map for the attested example. Sourced by
# script/deploy/verify.sh when CCV_VERIFY_EXTRA points here.

attested_verifier_src() {
    case "$1" in
        AttestedVerifier) echo "examples/attested/src/components/AttestedVerifier.sol:AttestedVerifier" ;;
        *) return 1 ;;
    esac
}

EXTRA_VERIFIER_SRC=attested_verifier_src
