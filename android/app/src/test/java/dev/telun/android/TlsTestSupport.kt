package dev.telun.android

/** A marker held by a test fake store (the production state is `TlsRotationStore.MarkerState`). */
internal class StoredMarker(val oldPublicKey: ByteArray?)
