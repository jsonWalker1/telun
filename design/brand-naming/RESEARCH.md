# Bridgey — Brand Naming Research

*Research date: 2026-11-01/02. Scope: research only. Nothing in the product,
repository, bundles, package IDs or existing brand assets was changed.*

Files in this directory:

| File | Contents |
|---|---|
| `RESEARCH.md` | this file: product understanding, competitive landscape, naming patterns, method, sources |
| `POSITIONING.md` | problem, emotional benefit, differentiation, personality, what the name should say |
| `NAMING_TERRITORIES.md` | seven territories, candidates, rationale and weaknesses |
| `SHORTLIST.md` | 15 candidates, scoring criteria, comparative matrix |
| `AVAILABILITY_RESEARCH.md` | software/app/company conflicts, domain checks, trademark status and next steps |
| `RECOMMENDATION.md` | top five with identity exploration, final recommendation, rejects, open uncertainties |

How to read the labels:

- **[Verified]**: confirmed in this session from a source listed at the end, or from the repository itself.
- **[Background]**: general industry knowledge not re-checked in this session. Treat as likely but unconfirmed.
- **[Interpretation]**: my analysis or opinion.

---

## 1. What the product is today

Sources: `README.md`, `features/README.md`, `ARCHITECTURE.md`, `core/`, the
state documents in the repo root, and project memory.

### 1.1 Implemented and hardware-tested (stable)  [Verified, repo]

- **Multi-device Core.** Independent encrypted sessions per device, per-device
  feature settings, and an explicit preferred device. One phone can pair with
  several Macs and each Mac with several phones. Every installation is an
  equal peer.
- **Identity and trust.** Pairing with a verification code, pinned signing
  identities and AES-GCM sessions. Discovery data is never trusted before
  authentication. Security hardening is in progress (Security v2, F12–F15
  hotfix).
- **Notifications** synchronized as *state*, with actions and replies.
- **Media Continuity.** Phone playback appears in the Mac menu bar and the Mac
  media keys control the phone. Commands report their real outcome.
- **Clipboard**, **Files** (streaming, retry), **Photos** (sync to a folder or
  Photos.app), **Calls** (answer/decline, dial from text), **Device status**,
  **Find & Ping**.
- **Truthful status and content-free diagnostics** as design principles.

### 1.2 Alpha, experimental or prototype  [Verified, repo]

- **Handoff** of web links and Apple Books passages (alpha).
- **Bluetooth LE fallback link** (experimental, debug builds, off by default).
- **KVM / remote input.** The phone acts as touchpad and keyboard for the
  Mac. Mouse is accepted and gestures are committed, but the feature is frozen.
- **Screen share**, view-only (experimental).
- **Nearby / ephemeral sharing**: designed, not implemented.
- **QR pairing**: spec draft (rev 2), not implemented.

### 1.3 Future and strategic  [Verified, memory/docs; direction not final]

- A **core rewrite** ("strangler" approach, new core next to the old one) is
  being considered. It would most likely go into a **new private repository**.
  The rewrite plan's step F0 explicitly includes "new name".
- Platforms beyond Android and macOS are possible but not planned in code.
- The product vision is a local-first, multi-device continuity *ecosystem*,
  not a single utility.

### 1.4 Facts that change the naming question  [Verified]

1. **The name "Bridgey" belongs publicly to the upstream project.** This
   repository is a fork of `github.com/singeol/bridgey` (MIT, author Semyon
   Mikhailov). The upstream project uses the name "Bridgey", the tagline "an
   open-source, local-first bridge between Android and macOS", and the domain
   **bridgey.ai**. The `website/` folder in this repo still points to
   bridgey.ai and the upstream GitHub. The MIT license covers the code. It
   grants **no rights to the name** (MIT has no trademark clause, but it also
   does not license marks). [Interpretation: not legal advice.]
2. **A second, unrelated open-source project called "Bridge"** (Bonevane,
   Apache-2.0) also targets Android ↔ Mac. It covers mirroring, clipboard,
   notifications and file drop, with a Swift menu-bar app. That is almost
   the same category.
3. **bridgey.com, bridgey.app, bridgey.dev and bridgey.ai are all registered**
   (RDAP/WHOIS, 2026-11-01).

[Interpretation] These three facts carry more weight than any subjective
naming score. If the product goes private or commercial, it would be building
on a name and domain that someone else uses publicly for the same product
category, next to a similarly named competitor.

---

## 2. Competitive landscape

### 2.1 Platform-owner ecosystems

| Owner | Names | Pattern | Notes |
|---|---|---|---|
| Apple | Continuity, Handoff, Universal Clipboard, AirDrop, Sidecar, Universal Control, iPhone Mirroring | Abstract umbrella concept (Continuity) with plain descriptive feature names; "Air-" and "Universal" prefixes | [Background] "Continuity" and "Handoff" are Apple's terms. Using them in a product name invites both confusion and legal attention. Bridgey already uses "Handoff" and "Media Continuity" as *feature* labels. Keep that internal or descriptive only. |
| Microsoft | Your Phone → **Phone Link** (PC), **Link to Windows** (phone) | Literal two-word descriptor | [Verified] renamed in 2022. Press reaction to the new name was negative ("a new name that people hate", TechRadar). |
| Samsung | **Quick Share**, **Multi Control**, Link to Windows preloaded | Literal feature descriptors under the Galaxy umbrella | [Verified] Samsung pages, 2023. |
| Google | Nearby Share → **Quick Share**; Quick Share ↔ AirDrop interop | Literal | [Verified] AirDrop interoperability announced 2025-11-20, starting with Pixel 10, peer-to-peer. [Interpretation] Platform owners are filling the "send a file" gap themselves, so a brand built around file transfer would age badly. |
| Intel | Unison | Abstract word | [Background, unverified this session] reported discontinued around 2025. A warning that a nice abstract name doesn't make up for a missing business reason. |

### 2.2 Independent and open-source

| Product | What it is | Naming pattern |
|---|---|---|
| **KDE Connect** | Mature open-source phone ↔ desktop integration (Linux-first; macOS builds exist) [Verified] | Org name + "Connect". Descriptive, owned by its community brand. |
| **LocalSend** | Cross-platform, local, encrypted file/message sending [Verified] | Literal compound (local + send). Excellent search clarity, low premium potential. |
| **Syncthing** | Continuous folder sync [Verified] | Literal compound (sync + thing). Casual and technical. |
| **PairDrop** | Browser-based local sharing, a fork of Snapdrop [Verified] | Literal compound (pair + drop) echoing AirDrop. |
| **Bridge** (Bonevane) | Android ↔ Mac/Windows mirroring, clipboard, notifications [Verified] | Literal metaphor. Directly collides with "Bridgey". |
| **Bounce Connect** | Paid native macOS app linking Android over Wi-Fi [Verified, directory listing] | Verb + "Connect". |
| **PhoneFerry** | Mac App Store app for Android → Mac file transfer [Verified] | Object + transport metaphor. Relevant because "Ferry" was a candidate here. |
| **Alcove** | Paid macOS notch app with live activities, media and notifications [Verified] | Evocative spatial noun. Relevant because it overlaps Bridgey's Mac surface (media, notifications). |
| Others seen | Sefirah, AirDroid, scrcpy, Pushbullet, OpenMTP, DroidDock, SyncMate | Mix of literal and coined. |

### 2.3 Naming patterns and crowded territories  [Interpretation]

**Crowded territory, avoid:**

- **Connection verbs and nouns:** Link, Connect, Bridge, Sync, Pair, Drop,
  Share, Send, Relay, Tether, Mesh, Thread, Loop, Beam, Cast. Every one of
  these is either used by a platform owner (Phone Link, Quick Share) or has
  several products in this exact category. *Thread* is also a smart-home
  protocol. *Tether* is the USDT stablecoin. *Mesh* and *Relay* are generic
  networking terms.
- **"Air-" / "Universal" / "Continuity" / "Handoff":** Apple vocabulary.
- **Duo pairs:** Duo, Duet, Tandem, Twin, Pair. Taken by Google Duo (retired
  but famous), Duet Display (second-screen app for Mac/iPad), and Tandem (a
  large language-exchange app, plus Tandem Diabetes Care and Tandem Bank). All
  [Background]. These also wrongly imply *exactly two* devices, while the
  product is multi-device.
- **Sanctuary nouns** (Haven, Harbor, Cove, Alcove): Haven is a well-known
  Guardian Project / Freedom of the Press security app for Android [Verified].
  Alcove is a macOS notch app [Verified]. The App Store has many "Cove" apps
  [Verified].

**Open opportunity:**

- **Relational, human nouns** that describe a *group* of trusted peers rather
  than a cable between two points. Nobody in the category uses this register.
- **Crafted, mechanical-precision metaphors** (orbit systems, instruments)
  that signal premium engineering rather than a utility.
- **A genuinely coined word.** Every dictionary-word `.com` checked was
  taken (see AVAILABILITY_RESEARCH.md). A coined word is the only route to an
  exact-match domain, but it costs more brand-building effort.

---

## 3. Method

1. Read the repository README, the features index, the memory of product
   state, and the upstream audit for fork/licensing context.
2. Mapped the competitive landscape with web search (sources below).
3. Generated seven naming territories (NAMING_TERRITORIES.md) and dropped
   weak or meaningless combinations early.
4. Shortlisted 15 names, including *Bridgey* as the baseline, and scored them
   on nine criteria (SHORTLIST.md).
5. Checked availability: web/app-store search for conflicts, registry
   WHOIS/RDAP for `.com`, `.app`, `.dev` and `.ai` (with a negative control
   to confirm that "404 = unregistered"). **No trademark database was
   queried** (see AVAILABILITY_RESEARCH.md §4).
6. Built identity concepts for the top five (RECOMMENDATION.md).

The specialist agents (product-manager, ux-designer) were not consulted. This
is a brand-strategy task, and the product and UX facts were already
documented in the repo and in the 2026-11-01 design study ("Quiet Bridge").

---

## 4. Sources

Competitive landscape:

- Upstream project: <https://github.com/singeol/bridgey>
- Bonevane "Bridge": <https://github.com/Bonevane/Bridge>
- Microsoft rename to Phone Link: <https://betanews.com/2022/03/31/phone-becomes-phone-link/>,
  <https://www.techradar.com/news/windows-11-gets-overhauled-your-phone-app-with-a-new-name-that-people-hate>
- Samsung connected experiences: <https://news.samsung.com/us/expanding-the-galaxy-ecosystem-ultimate-connected-experiences-between-galaxy-devices>
- Quick Share ↔ AirDrop: <https://techcrunch.com/2025/11/20/androids-quick-share-now-works-with-iphones-airdrop-starting-with-the-pixel-10-lineup>
- Phone Link / KDE Connect alternatives: <https://alternativeto.net/software/your-phone/>, <https://alternativeto.net/software/kde-connect>
- Bounce Connect: <https://alternativeto.net/software/bounce-connect>
- PhoneFerry: <https://alternativeto.net/software/phoneferry/about/>
- Alcove: <https://alternativeto.net/software/alcove/about>, <https://www.slashgear.com/2175261/macos-apps-give-features-apple-doesnt-include/>
- FOSS sharing overview: <https://thejeshgn.com/2025/05/12/linked-list-foss-apps-for-sharing-files-between-devices>

Name conflicts: see the per-name sources in AVAILABILITY_RESEARCH.md.
