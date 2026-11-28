# Telun launch playbook

Derived 2026-11-22 from `CASE_STUDIES.md`. Each rule names the case it comes from. Not yet discussed
with the maintainer: these are recommendations, not decisions. Decisions go in the "Decisions" section
at the end once taken.

**R1. Demo before features.** Every public post opens with a silent loop of at most 10 seconds, with no
logo intro. *(notch apps, CleanShot)*

**R2. The notch is the hook; the phone is the moat.** Show the gesture ending on the Android phone.
Notch-only features get cloned for free. *(boring.notch vs NotchNook)*

**R3. Frame the gap, not an enemy.** "Apple has no Continuity for Android, and Phone Link is
Windows-only." Never be anti-Apple (POSITIONING.md §5). *(Unison, Phone Link)*

**R4. Don't fight LocalSend on file transfer.** Give a one-line answer and move on. *(LocalSend; POSITIONING.md §3)*

**R5. The waitlist is a recruiting form.** Ask for email, phone model, Mac model and macOS version.
Invite testers in waves of 20–30, weighted towards Samsung. *(Raycast)*

**R6. The beta is free; feedback is the price.** Keep one owned channel (Discord or a mailing list) and
a feedback form. *(Raycast)*

**R7. Launch sequence for one part-time maintainer.** Each step has a go/no-go threshold in R13.
- Weeks 0–2: a landing page with a waitlist and two loops.
- Weeks 2–8: build in public.
  - One clip a week on X/Threads, YouTube Shorts and TikTok.
  - One r/macapps post that follows the rules: developer flair, disclosure, reply to every comment.
- Weeks 8–14: closed beta in waves.
- Launch week:
  - Tuesday: Product Hunt, with a launch-day-only discount.
  - Wednesday: Show HN. Keep it plain and technical, and be honest about the unaudited protocol.
  - Thursday: story posts in r/macapps and r/GalaxyS23 / r/samsung.
  - The same week: pitch emails to MacStories, 9to5Mac, iDownloadBlog, ifun.de, appgefahren and Czech outlets.
- *(CleanShot, notch apps, LocalSend)*

**R8. Pitch the press their headline.** "Your Android phone, in your Mac's notch." *(NotchNook press wave)*

**R9. Re-launch on versions.** Each major version gets a new loop and a short discount. *(MacWhisper)*

**R10. Answer the fear of abandonment.** One-time purchase, no account, no server, keeps working offline.
Never say "audited" or "military-grade"; say "encrypted, stays on your network". *(Unison)*

**R11. Pricing (recommendation; open decision): a free core plus a one-time Pro.** All prices are
**estimates** placed between the notch apps ($13–19) and CleanShot ($35 + $19/yr).
- Free: pairing, notifications, clipboard, files.
- Pro: the notch surface, calls in the notch, Photo Sync, several Macs or phones.
- Pro costs about $19–29 one-time, including 1 year of updates; optional renewal about $12–15/yr.
- Launch discount: about 20%, on launch day only.
- Sell the licence on the Mac and keep the Android app free. Whether that keeps Telun clear of Google
  Play billing **needs verification**.
- Setapp is a later second channel; its usage-based payout rewards apps used daily.
- Never sell two-way Mac call audio, because the BTstack licence is non-commercial.

**R12. First demo video, 0–10 s.** The Mac-side flow is verified in `docs/reskin.md:63-70`.

| Time | Shot |
|---|---|
| 0.0–1.5 s | Tight shot on the MacBook notch, dark wallpaper; the S23 Ultra lies face up beside the trackpad |
| 1.5–3.5 s | Drag a photo from Finder to the top; the notch grows down: "Drop to send · Galaxy S23 Ultra" |
| 3.5–5.0 s | Drop; progress runs in the notch |
| 5.0–7.5 s | Cut to the phone: the received-file notification, then the photo opens (the Live Update only once HW-verified) |
| 7.5–10 s | The notch settles; a card: "Telun. Your Android phone, in your Mac's notch. No account. No cloud." |

- No voice-over; it must work with the sound off.
- Real speed, no speed ramping.
- The second video, once HW-verified: an incoming call in the notch.
- Keep the Labs camera pill out of launch videos: the accessibility-service policy risk.

**R13. Go/no-go metrics without in-app telemetry.** All thresholds are **estimates** (judgment calls).

| Step | Measured with | Go |
|---|---|---|
| Landing page + clips (weeks 0–8) | Waitlist count at the form provider; cookieless analytics or server logs | ≥ 300 sign-ups, ≥ 40% of them Mac + Android |
| Build in public | Views, saves, "when?" replies | One clip > 20k views, or ≥ 3 organic press/newsletter mentions |
| Beta | Feedback form, weekly email check-in, crash reports sent by hand | ≥ 50% of invitees still connected after 2 weeks (self-reported) |
| Launch | Payment processor, download counts, Play Console installs | ≥ 100 Pro sales in 30 days; under 30 → rethink positioning or price |

**R14. Luck versus effort.** Press pick-up and virality are mostly luck: NotchNook and LocalSend broke
out through outlets they didn't control. What the maintainer controls is a steady weekly clip and fast
replies in threads. Plan to keep that up for 3–6 months.

## Risks

- **Trust:** HN will probe the custom, unaudited crypto. Disclose it up front.
- **Copycats:** a free open-source clone could copy the notch surface.
- **Platform policy:** the camera pill relies on an accessibility service.
- **Support load:** background limits vary by phone maker.
- **BTstack licence:** don't mention two-way call audio.

## Open decisions (maintainer)

1. Licence and openness. A closed repo rules out the GitHub growth path that boring.notch and LocalSend used.
2. The exact price and how features split between Free and Pro.
3. Distribution: direct sales, Setapp, Play, or a mix.
4. Is "Telun" final before the first press pitch? (`~/projekty/telun/marketing/brand/brand-naming/DECISION.md` says provisional.)
5. Waitlist host and analytics that fit a no-telemetry brand.

## Decisions

(none yet)
