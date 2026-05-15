# LP-0016: Anonymous Forum with Threshold Moderation

A privacy-preserving forum system built on the **Logos Execution Zone (LEZ)** blockchain, implementing anonymous posting with N-of-M threshold moderation and cryptographic member revocation.

## Overview

This submission implements the complete LP-0016 prize specification: a forum protocol where members can post anonymously with ZK proofs, moderators can issue strikes via threshold consensus, and K accumulated strikes cryptographically reconstruct the offender's secret key — enabling on-chain slashing and retroactive deanonymization of all their historical posts.

### Key Properties

- **Post Unlinkability** — Each post generates a unique tracing tag via `SHA256(NSK ∥ H(M) ∥ Salt)`, making posts computationally indistinguishable from random without the NSK
- **Retroactive Linkability** — Upon K strikes, the reconstructed NSK allows deterministic identification of all historical posts by the slashed member
- **N-of-M Threshold Moderation** — No single moderator can unilaterally strike a member; requires N independent agreements
- **Two-Tier Shamir Secret Sharing** — Per-post shares (Tier 1) feed into a global polynomial (Tier 2) whose root is the member's NSK

## Architecture

The project spans three repositories:

```
logos-anonymous-forum/                  # This repo: On-chain programs + Rust SDK
├── programs/membership_registry/       # On-chain program logic (guest-safe)
│   └── src/
│       ├── state.rs                    # ForumInstance: admin, K/N/M params, registry, stakes
│       ├── initialize.rs              # Create forum with configurable parameters
│       ├── register.rs                # Register commitment + debit stake
│       ├── slash.rs                   # Revoke membership + confiscate per-member stake
│       └── verify_post.rs             # Registry root validation + tracing tag anti-replay
│
├── program_methods/guest/src/bin/
│   ├── membership_registry.rs          # SPEL guest program (4 instructions)
│   └── forum_membership_proof.rs       # ZK circuit: membership + non-revocation + tag
│
├── logos_moderation_sdk/               # Forum-agnostic moderation library
│   └── src/
│       ├── clients/                    # MemberClient, ModeratorClient, SlashAggregator
│       ├── crypto/                     # SSS (sharks), Schnorr (BIP-340)
│       ├── ffi.rs                      # C-ABI FFI layer for Basecamp integration
│       └── types.rs                    # Data structures and serialization
│
├── integration_tests/                  # Test harness (E2E test requires LEZ workspace)
├── docs/protocol.md                    # Formal protocol specification
├── membership_registry.idl.json        # SPEL-generated IDL
├── logos_moderation_sdk.h              # C header (cbindgen)
└── demo.sh                             # Standalone build & test demo

anonymous_forum_core/                   # Repository 2: Logos Basecamp Core Module
├── flake.nix                           # Nix build (logos-module-builder)
├── metadata.json                       # Module config (type: core)
├── CMakeLists.txt                      # CMake with logos_module() macro
├── lib/
│   ├── liblogos_moderation_sdk.so      # Pre-built Rust SDK (.so)
│   └── logos_moderation_sdk.h          # C header (cbindgen)
└── src/
    ├── forum_core_interface.h          # Qt interface (Q_DECLARE_INTERFACE)
    ├── forum_core_plugin.h             # Plugin header with extern "C" FFI
    └── forum_core_plugin.cpp           # FFI wrapper implementation

anonymous_forum_ui/                     # Repository 3: Logos Basecamp UI Module
├── flake.nix                           # Nix build (mkLogosQmlModule)
├── metadata.json                       # Module config (type: ui_qml)
└── qml/Main.qml                        # 3-view QML interface
```

## On-Chain Program: Membership Registry

The membership registry is implemented as a **SPEL framework** guest program, compiled to RISC-V and executed inside the RISC Zero ZKVM. It exposes four instructions:

| Instruction | Description | Access Control |
|-------------|-------------|----------------|
| `initialize_forum` | Creates forum instance with K, N, M parameters | Signer becomes admin |
| `register_member` | Registers commitment to Merkle tree, debits stake from member balance | Signer (member) |
| `verify_post` | Validates registry root consistency and records tracing tag (anti-replay) | Permissionless |
| `slash_member` | Revokes membership given reconstructed NSK, confiscates stake to admin | Admin only |

### Account Model

Forum state is stored in a PDA account per forum instance (`pda = ["forum", forum_id]`), enabling multiple independent forum instances per deployment. It contains:

- `admin_pubkey: [u8; 32]` — Admin identity for slash authorization
- `k_strikes / n_moderators / m_moderators` — Configurable threshold parameters
- `registry: MerkleTree` — Sparse Merkle Tree of member commitments
- `registered_commitments: Vec<[u8; 32]>` — Raw commitment bytes for slash verification
- `revoked_commitments: Vec<[u8; 32]>` — Blacklist of slashed commitments
- `member_stakes: Vec<([u8; 32], u64)>` — Per-member stake tracking
- `used_tracing_tags: Vec<[u8; 32]>` — Anti-replay set for post verification

### ZK Membership Proof Circuit

The `forum_membership_proof` guest binary is a standalone ZK circuit that proves three properties without revealing the poster's identity:

1. **Inclusion** — The member's commitment exists in the registry Merkle tree
2. **Non-revocation** — The commitment is not in the blacklist
3. **Tag integrity** — The tracing tag was correctly derived from the member's NSK

## Off-Chain Library: logos_moderation_sdk

A standalone, forum-agnostic Rust crate that handles all off-chain cryptographic operations. It operates on abstract byte identifiers and makes no assumptions about the forum implementation.

### Public API

```rust
// Member: prepare a post with ECDH-encrypted SSS shares
let mut member = MemberClient::new(nsk, k_strikes);
let post = member.prepare_post(&message, &post_salt, &moderator_pubkeys, n_threshold)?;
// post.tracing_tag    — [u8; 32], unique per-post identifier
// post.encrypted_shares — one per moderator, ECDH-encrypted Shamir share

// Moderator: decrypt share, sign, and issue strike certificate
let moderator = ModeratorClient::new(private_key);
let certificate = moderator.issue_strike(post.tracing_tag, &post.encrypted_shares[mod_index], mod_index)?;

// Aggregator: reconstruct per-post secret (Tier 1), then NSK (Tier 2)
let aggregator = SlashAggregator::new(n_threshold, k_strikes, &moderator_pubkeys);
let s_post = aggregator.reconstruct_strike(&post.tracing_tag, &certificates)?;
// ... after K strikes:
let nsk = aggregator.reconstruct_nsk(&accumulated_strikes)?;
```

### WASM Bindings

All three clients are exposed via `wasm-bindgen` for use in the Logos Basecamp web application:
- `WasmMemberClient` — Post preparation and proof generation
- `WasmModeratorClient` — Strike issuance and certificate creation  
- `WasmSlashAggregator` — Strike/NSK reconstruction

## Logos Basecamp Integration

The forum protocol is fully integrated into Logos Basecamp as a native modular application via three layers:

### FFI Layer (`logos_moderation_sdk/src/ffi.rs`)

The Rust SDK is compiled to a C-compatible shared library (`liblogos_moderation_sdk.so`) with a C header generated by `cbindgen`. This enables cross-language interop:

```bash
# Compile .so
cargo build -p logos_moderation_sdk --release

# Generate C header
cbindgen --crate logos_moderation_sdk --output logos_moderation_sdk.h --lang c
```

### Core Module (`anonymous_forum_core`)

A C++ Qt plugin that wraps the Rust FFI functions as `Q_INVOKABLE` methods, published via Logos IPC (Qt RemoteObjects). Built with `logos-module-builder`:

```bash
cd anonymous_forum_core
nix build
```

### UI Module (`anonymous_forum_ui`)

A QML interface with 3 views (Register, Post, Moderate) that calls the core module via `logos.callModule()`. Built with `mkLogosQmlModule`:

```bash
cd anonymous_forum_ui
nix run --impure    # Launches standalone app with both modules
```

### Data Flow

```
QML UI ──logos.callModule()──► Core Module (C++ Qt) ──FFI──► Rust SDK (.so)
  │                                 │                           │
  │         Logos IPC               │      extern "C"           │
  │    (Qt RemoteObjects)           │    (cbindgen header)      │
  ▼                                 ▼                           ▼
User Input              ForumCorePlugin.cpp         liblogos_moderation_sdk.so
```

## Prerequisites

- Rust toolchain 1.90+ (`rustup update stable`)

For full E2E testing (optional, requires LEZ workspace):
- [RISC Zero toolchain](https://dev.risczero.com/api/zkvm/install) (`rzup install`)
- Docker (for reproducible builds)

## Build

```bash
# Build SDK and on-chain program
cargo build --release -p logos_moderation_sdk -p membership_registry

# Verify compilation
cargo check
```

## Run Tests

### Standalone (no LEZ infrastructure required)

```bash
# Run the demo script (build + test + verify)
./demo.sh

# Or manually:
cargo test -p logos_moderation_sdk
cargo test -p membership_registry
```

### Full E2E Test (requires LEZ workspace)

The full lifecycle test (ZK proofs + on-chain slash) requires the LEZ workspace:

```bash
# 1. Clone the LEZ repository
git clone https://github.com/logos-blockchain/logos-execution-zone
cd logos-execution-zone

# 2. Copy programs and SDK into the LEZ workspace
cp -r /path/to/logos-anonymous-forum/programs/membership_registry programs/
cp -r /path/to/logos-anonymous-forum/logos_moderation_sdk .

# 3. Run the E2E test
HOST_CC=gcc cargo test --release -p integration_tests \
    -- test_forum_e2e_full_lifecycle --nocapture
```

> **Note:** `HOST_CC=gcc` is required on Linux to prevent the risc0 C toolchain from being used when compiling host-side `ring` cryptography dependencies.

## Generate IDL

A pre-generated IDL is included at `membership_registry.idl.json`. To regenerate, install the [SPEL CLI](https://github.com/logos-co/spel):

```bash
cargo install --path /path/to/spel --bin spel --force
spel generate-idl program_methods/guest/src/bin/membership_registry.rs
```

## Demo

```bash
chmod +x demo.sh
./demo.sh
```

The demo script builds and verifies all standalone components:
1. Build SDK and on-chain program (`cargo build --release`)
2. Run SDK tests (`cargo test -p logos_moderation_sdk`)
3. Verify program compilation (`cargo check -p membership_registry`)

## Protocol Specification

See [docs/protocol.md](docs/protocol.md) for the formal specification covering:
- Unlinkability argument with formal proofs
- Retroactive deanonymization property
- N-of-M threshold security model
- Two-tier collusion resistance analysis
- Game-theoretic deterrence mechanisms

## Success Criteria Mapping

| Criterion | Status | Implementation |
|-----------|--------|----------------|
| Member register + stake + anonymous post proof | ✅ | `register_member` instruction + `forum_membership_proof` circuit |
| Post unlinkability | ✅ | SHA256(NSK ∥ H(M) ∥ Salt) with per-post random salt |
| Retroactive linkability upon slash | ✅ | NSK exposure enables deterministic tag recomputation |
| N-of-M moderation certificates | ✅ | `ModeratorClient` + `SlashAggregator` in SDK |
| K strikes → slash transaction | ✅ | `reconstruct_nsk()` → `slash_member` instruction |
| Revoked commitment → post rejection | ✅ | Blacklist check in ZK circuit |
| Parameterisable K and N-of-M | ✅ | Set at `initialize_forum` time |
| Forum-agnostic library | ✅ | `logos_moderation_sdk` crate |
| IDL via SPEL framework | ✅ | `#[lez_program]` with `#[instruction]` annotations |
| WASM bindings for Basecamp | ✅ | `WasmMemberClient`, `WasmModeratorClient`, `WasmSlashAggregator` |
| FFI shared library for Basecamp | ✅ | `liblogos_moderation_sdk.so` + C header via `cbindgen` |
| Logos Basecamp core module | ✅ | `anonymous_forum_core` — C++ Qt plugin with `logos-module-builder` |
| Logos Basecamp UI module | ✅ | `anonymous_forum_ui` — QML 3-view interface with `mkLogosQmlModule` |
| Module IPC integration | ✅ | `logos.callModule()` → Core → Rust FFI, verified via standalone app |

## Repositories

| Repository | Description |
|------------|-------------|
| [logos-anonymous-forum](https://github.com/syafiqeil/logos-anonymous-forum) | On-chain programs + Rust SDK (this repo) |
| [anonymous_forum_core](https://github.com/syafiqeil/anonymous_forum_core) | Logos Basecamp core module (C++ Qt plugin) |
| [anonymous_forum_ui](https://github.com/syafiqeil/anonymous_forum_ui) | Logos Basecamp UI module (QML) |
| [Implementation PR](https://github.com/logos-blockchain/logos-execution-zone/pull/465) | Original PR to LEZ repository |

## License

See repository root for license information.
