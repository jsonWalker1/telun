package dev.bridgey.android

/**
 * A phone number reduced to an optional leading "+" and digits, or null. Only the usual formatting is accepted
 * (spaces, dashes, dots, parentheses, one leading "+"), and 3 to 15 digits: nothing that dials a code or an extension.
 */
internal fun normalizedPhoneNumber(value: String): String? {
    val text = value.trim()
    val plus = text.startsWith('+')
    val rest = if (plus) text.drop(1) else text
    if (rest.any { it !in '0'..'9' && it !in "-(). " }) return null
    val digits = rest.filter { it in '0'..'9' }
    if (digits.length !in 3..15) return null
    return (if (plus) "+" else "") + digits
}
