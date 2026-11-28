package flyme.config;

/**
 * Minimal FlymeFeature flags for m2392 hardware capabilities
 * (mEngine X-axis LRA motor + Goodix GW9628 optical fingerprint),
 * bundled in meizu-brand-compat.jar for Flyme Wallet / Account / MzPay.
 */
public final class FlymeFeature {
    public static final boolean SHELL_HAPTICFEEDBACK_MOTOR = true;
    public static final boolean SHELL_FINGERPRINT = true;
    public static final boolean SHELL_FINGERPRINT_KEY = false;
    public static final boolean SHELL_UNDER_GLASS_FINGERPRINT = true;
    public static final boolean SYSTEM_SUPPORT_MEIZUPAY_SWITCH = true;
    public static final boolean SMART_DOUBLE_POWER_KEY = true;
    public static final boolean SUPPORT_SMART_KEY_FUNCTION_FLYME_PAY = true;
    public static final boolean SUPPORT_AAC_RICHTAP = true;
    public static final boolean USE_QCOM_VIBRATE = false;

    private FlymeFeature() {}
}
