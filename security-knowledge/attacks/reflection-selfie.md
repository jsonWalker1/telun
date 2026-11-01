# Reflection, rerouting and the Selfie attack (PSK)

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
With a shared symmetric key, an attacker can send a party's own message back to it (reflection)
or route it to a different holder of the same key (rerouting). Selfie is the TLS 1.3 PSK case
where one endpoint acts as both client and server.

## 2. Mechanism / property
- PSK authentication "implicitly assumes ... each PSK is known to exactly one client and one
  server and they never switch roles". Verified: [RFC9257 §4, standards/rfc9257.txt:127–141].
- With group-shared PSKs, a non-member can reroute handshakes; Selfie is the special case where
  a connection is rerouted "from the client to the server on the same endpoint"; this is
  identity misbinding. Verified: [RFC9257 §4.1, rfc9257.txt:142–199].
- TLS 1.3 restates it and points to RFC 9257 / RFC 9258 importers. Verified: [RFC9846 App. F.8, rfc9846.txt:6971–6983].
- Importers bind an external PSK to a target protocol/KDF. Headings verified: [RFC9258 §5.1, rfc9258.txt:168–261; §5.2, 262–296].

## 3. Preconditions
Same key material usable in both directions or by more than two parties; messages not bound
to role/direction (same labels, same MAC keys, same AAD).

## 4. Impact
A party "authenticates" itself or the wrong peer; peer authentication fails without any key compromise.

## 5. Sources
RFC 9257 §4, §4.1 · RFC 9846 App. F.8 · RFC 9258 §5. Not local: Selfie paper (`drucker-gueron-selfie-2019`, not read).

## 6. Where to check in Bridgey
- Who knows the QR secret? (Mac, the scanning phone, and anyone who saw the screen.) RFC 9257 §4
  assumes exactly one client and one server: which mechanism authenticates each side when that
  assumption fails?
- Are roles fixed (who may send which message), and is every direction separated by its own
  labels, MAC/finished keys, AEAD keys, AAD and item tags? Check each one, not just one of them.
- Could a device ever act as both initiator and responder of the same pairing (e.g. Mac↔Mac)?

## 7. Open questions
- If Mac↔Mac pairing returns, roles are no longer fixed by platform: revisit this card.
