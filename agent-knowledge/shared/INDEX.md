# Shared knowledge — index

| File | Read when | Contents |
|---|---|---|
| [QUALITY_STANDARD.md](QUALITY_STANDARD.md) | **Every task** | Severity, confidence, evidence and citation rules, finding format, recommendation test, handoff contract, per-agent conclusions |
| [PRODUCT.md](PRODUCT.md) | Any task touching scope, a feature, or "does Bridgey do X?" | Mission, positioning, platforms, feature status table, direction, what not to assume |
| [ARCHITECTURE_FACTS.md](ARCHITECTURE_FACTS.md) | Any change to code structure, routing, multi-device, transport, features | Peer model, layers, security distinctions, selection vs preferred vs routing, delivery classes, BLE allowlist |
| [TRUST_AND_SECURITY_MODEL.md](TRUST_AND_SECURITY_MODEL.md) | Pairing, trust, forget, sessions, permissions, data leaving the device | Identity/trust/presence/authorization, pairing vs session record security, current weaknesses, privacy rules |
| [PLATFORM_CONSTRAINTS.md](PLATFORM_CONSTRAINTS.md) | Anything platform-specific: lifecycle, permissions, background, UI toolkit | macOS 13+/SwiftUI+AppKit facts, Android 26–36/Compose facts, FGS types, Doze, edge-to-edge, test hardware |
| [GLOSSARY.md](GLOSSARY.md) | Writing user-facing copy or reports | Project terms with their exact meaning |
| [SOURCE_REGISTER.md](SOURCE_REGISTER.md) | Citing a shared source | Repository sources and the few external ones used here |

Topic lookup:

| Topic | Go to |
|---|---|
| "Is feature X implemented?" | PRODUCT.md §3, then the feature README in `features/<x>/` |
| selectedDeviceId / preferredDeviceID / activePeer | ARCHITECTURE_FACTS.md §4 |
| What may travel over BLE | ARCHITECTURE_FACTS.md §5 |
| Forget, re-pair, trust pin | TRUST_AND_SECURITY_MODEL.md §2–§3 |
| What diagnostics/exports may contain | TRUST_AND_SECURITY_MODEL.md §5 |
| Background execution, FGS, Doze | PLATFORM_CONSTRAINTS.md §2 |
| Severity of a finding | QUALITY_STANDARD.md §1 |
