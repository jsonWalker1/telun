# hw-key-auth-spike

Throwaway spike, **not part of Telun**: its own applicationId (`dev.bridgey.keyspike`), its own Keystore alias
(`telun.spike.auth.v1`), no pairing, no network, no Telun code. It answers the Android unknowns of
`docs/qr-pairing-v2/KEY_USE_LIMITATION_DESIGN.md` (A1-A5, A11, A12) on a real phone. It never touches the Telun
identity key (`bridgey.identity.p256.v1`). Built directly with its own `./gradlew assembleDebug` (owner-approved
exception to "builds only via ./build.sh", because build.sh builds only :app).
