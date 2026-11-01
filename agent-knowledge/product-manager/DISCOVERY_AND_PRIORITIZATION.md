# Discovery and prioritisation (adapted to Bridgey)

## 1. Four risks (Cagan, SVPG 2017) — answer each before recommending BUILD
| Risk | Bridgey question |
|---|---|
| Value | Which job does it serve? Who has asked, or what evidence of the problem exists (maintainer pain, issues, comparable products)? |
| Usability | Can it be understood on both platforms with the existing concepts (pair, forget, device)? |
| Feasibility | Does it fit Core boundaries, platform limits (background, permissions, BLE), and existing test hardware? Does it need a wire change? |
| Viability (Bridgey version) | Does it respect local-first, no telemetry, least privilege, maintainability by one person, and the security roadmap? |

## 2. Appetite instead of estimate (Shape Up, Singer)
State the appetite: how much time the item **deserves** (e.g. "two evenings", "two weeks part-time"),
then shape scope to fit. If an item does not fit its appetite, cut scope or stop (circuit breaker), do
not extend by default.

## 3. Prioritisation score (RICE adapted; Intercom)
Use as decision support, not as law.

| Factor | Bridgey meaning | Scale |
|---|---|---|
| Reach | How often the job occurs for the target user | daily 3 · weekly 2 · monthly 1 · rare 0.5 |
| Impact | Effect when it occurs | massive 3 · high 2 · medium 1 · low 0.5 · minimal 0.25 |
| Confidence | Evidence strength | 100% observed by maintainer/HW · 80% strong analogy · 50% assumption |
| Effort | Part-time maintainer weeks, including HW testing and both platforms | number |
| **Risk modifiers** | Security exposure added (−), security debt removed (+), new permission (−), wire change (−) | state explicitly |

Score = Reach × Impact × Confidence ÷ Effort, then apply the modifiers in words. Show the table.

## 4. Cheap validation (no analytics)
Order from cheapest:
1. Check the repo and research docs: has this been explored (`docs/md11/`)?
2. Maintainer walkthrough of the current flow on HW; write down the friction.
3. Paper/Penpot mock or text-only flow reviewed by ux-designer.
4. Spike behind a debug flag (`experiments/` or `#if DEBUG`), removed if it fails.
5. Ship to the maintainer's own devices, observe for a week (soak), then decide.

## 5. Output decisions
`BUILD` (value clear, scope fits appetite) · `BUILD SMALLER` (with the cut scope) · `VALIDATE FIRST`
(name the cheapest validation) · `DO NOT BUILD` (with reason). Always list out-of-scope items.
