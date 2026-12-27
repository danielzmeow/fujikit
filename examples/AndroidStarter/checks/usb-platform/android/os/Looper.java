package android.os;

/** JVM test double only. Never include these classes in an Android app. */
public final class Looper {
    private static final Looper MAIN = new Looper();
    public static boolean foreground;
    public static Looper getMainLooper() { return MAIN; }
    public static Looper myLooper() { return foreground ? MAIN : null; }
}
