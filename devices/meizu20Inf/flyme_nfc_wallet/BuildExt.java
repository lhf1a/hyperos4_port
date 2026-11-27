package android.os;

/**
 * Minimal Flyme BuildExt compatibility class bundled in meizu-brand-compat.jar
 * (loaded ONLY by the 5 Flyme Wallet / UnionPay / SmartCard / MzAccount / MzPay apps).
 */
public final class BuildExt {
    public static final String MZ_MODEL = "M2392";
    public static final boolean IS_MX4 = false;
    public static final boolean IS_MX5_PRO = false;
    public static final boolean IS_SHOPDEMO = false;
    public static final boolean IS_TABLET = false;

    private BuildExt() {}

    public static boolean isMzProduct() {
        return true;
    }

    public static boolean isFlymeRom() {
        return true;
    }

    public static boolean isProductInternational() {
        return false;
    }

    public static boolean isShopDemoVersion() {
        return false;
    }
}
