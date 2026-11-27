package android.content;

/**
 * Minimal Flyme ContextExt compatibility class bundled in meizu-brand-compat.jar
 * (loaded ONLY by the 5 Flyme Wallet / UnionPay / SmartCard / MzAccount / MzPay apps)
 * to prevent ClassNotFoundException -> IllegalArgumentException in MeizuPay PhoneUtils.
 */
public final class ContextExt {
    public static final String DEVICE_STATE_SERVICE = "device_states";

    private ContextExt() {}
}
