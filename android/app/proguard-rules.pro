# Telun uses no reflection-based application models. Keep this file for
# release-specific rules as plugins are added.

# REL-14: a release build carries no debug logs. R8 removes these calls together with the string
# building for their arguments. Log.w and Log.e stay: they report real failures.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}
