package com.meizu.nfc.compat;

import android.content.ComponentName;
import android.content.Context;
import android.os.Binder;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;
import android.provider.Settings;
import android.util.Log;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Map;

/**
 * Lightweight Flyme/NXP INxpNfcAdapter Binder bridge returned by HyperOS 4
 * NfcService$NfcAdapterService.getNfcAdapterVendorInterface("nxp").
 *
 * Implements the exact Flyme 12.5.1 `com.nxp.nfc.INxpNfcAdapter` AIDL wire protocol
 * (TX 0x01..0x22) and delegates directly onto HyperOS 4 NQNfcNci.apk's existing
 * NfcService, MiNfcAdapterService, internal NxpNfcAdapter, NativeNfcSecureElement,
 * and NativeNfcManager (SN100/SN110T JNI).
 */
public final class NxpNfcAdapterBridge extends Binder {
    private static final String TAG = "MzNxpNfcBridge";
    private static final String DESCRIPTOR = "com.nxp.nfc.INxpNfcAdapter";

    private static final int TX_DEFAULT_ROUTE_SET = 0x01;
    private static final int TX_MIFARE_DESFIRE_ROUTE_SET = 0x02;
    private static final int TX_MIFARE_CLT_ROUTE_SET = 0x03;
    private static final int TX_NFCF_ROUTE_SET = 0x04;
    private static final int TX_GET_ACTIVE_SE_LIST = 0x05;
    private static final int TX_GET_EXTRAS_INTERFACE = 0x06;
    private static final int TX_MPOS_SET_READER_MODE = 0x07;
    private static final int TX_MPOS_GET_READER_MODE = 0x08;
    private static final int TX_STOP_POLL = 0x09;
    private static final int TX_CHANGE_DISCOVERY_TECH = 0x0a;
    private static final int TX_START_POLL = 0x0b;
    private static final int TX_GET_FW_VERSION = 0x0c;
    private static final int TX_SET_CONFIG = 0x0d;
    private static final int TX_SELECT_UICC = 0x0e;
    private static final int TX_GET_MAX_AID_ROUTING_TABLE_SIZE = 0x0f;
    private static final int TX_GET_COMMITTED_AID_ROUTING_TABLE_SIZE = 0x10;
    private static final int TX_GET_SELECTED_UICC = 0x11;
    private static final int TX_ACTIVATE_SE_INTERFACE = 0x12;
    private static final int TX_DEACTIVATE_SE_INTERFACE = 0x13;
    private static final int TX_SET_FIELD_DETECT_MODE = 0x14;
    private static final int TX_IS_FIELD_DETECT_ENABLED = 0x15;
    private static final int TX_DO_WRITE_T4T_DATA = 0x16;
    private static final int TX_DO_READ_T4T_DATA = 0x17;
    private static final int TX_NFC_SELF_TEST = 0x18;
    private static final int TX_CONFIGURE_SECURE_READER = 0x19;
    private static final int TX_START_EXTENDED_FIELD_DETECT = 0x1a;
    private static final int TX_STOP_EXTENDED_FIELD_DETECT = 0x1b;
    private static final int TX_START_CARD_EMULATION = 0x1c;
    private static final int TX_START_RSSI_MODE = 0x1d;
    private static final int TX_STOP_RSSI_MODE = 0x1e;
    private static final int TX_IS_RSSI_ENABLED = 0x1f;
    private static final int TX_SET_LISTEN_TECH_MASK = 0x20;
    private static final int TX_GET_DEFAULT_AID_ROUTE_LOC_MZ = 0x21;
    private static final int TX_CHANGE_RF_PARAMS = 0x22;

    private static final String FLYME_ESE_PKG = "com.meizu.mznfcpay";
    private static final String FLYME_ESE_CLS = "com.meizu.payment.PaymentServiceSMX";
    private static final String FLYME_ESE_FLAT = FLYME_ESE_PKG + "/" + FLYME_ESE_CLS;
    private static final String XIAOMI_ESE_PKG = "com.android.nfc";
    private static final String XIAOMI_ESE_CLS = "com.android.nfc.cardemulation.ESEWalletDummyService";

    private static volatile NxpNfcAdapterBridge sInstance;

    /**
     * Used by patched HyperOS CardEmulationManager (WALLET_FUSION) so FlymePay's
     * eSE off-host payment service is recognized as an eSE wallet (ROUTE_ID_SMX = 1)
     * instead of being forced to Host/HCE (ROUTE_ID_HOST = 0).
     */
    public static boolean isEseWalletComponent(ComponentName cn) {
        if (cn == null) {
            return false;
        }
        String pkg = cn.getPackageName();
        String cls = cn.getClassName();
        if (XIAOMI_ESE_PKG.equals(pkg) && XIAOMI_ESE_CLS.equals(cls)) {
            return true;
        }
        return FLYME_ESE_PKG.equals(pkg) && FLYME_ESE_CLS.equals(cls);
    }

    /**
     * Used by patched NfcService$MiNfcAdapterService.setSeRouting(int):
     * HyperOS Settings (MiuiNfcPayPreferenceController.onResume) assumes only
     * ESEWalletDummyService uses eSE and calls setSeRouting(0) whenever any other
     * default payment component is selected. Keep SE routing on eSE (1) when
     * FlymePay's off-host PaymentServiceSMX is the active default payment app.
     */
    public static int normalizeSeRoute(Object nfcService, int seNum) {
        if (seNum != 0 || nfcService == null) {
            return seNum;
        }
        try {
            Field fCtx = findField(nfcService.getClass(), "mContext");
            Object ctxObj = (fCtx != null) ? fCtx.get(nfcService) : null;
            if (ctxObj instanceof Context) {
                String defComp = Settings.Secure.getString(
                    ((Context) ctxObj).getContentResolver(),
                    "nfc_payment_default_component"
                );
                if (FLYME_ESE_FLAT.equals(defComp)) {
                    Log.i(TAG, "Keeping SE route on eSE (1) for default FlymePay wallet");
                    return 1;
                }
            }
        } catch (Throwable t) {
            Log.w(TAG, "normalizeSeRoute failed: " + t);
        }
        return seNum;
    }

    private final Object mNfcService;
    private volatile Field fContext;
    private volatile Field fDeviceHost;
    private volatile Field fMiNfcAdapter;
    private volatile Field fSecureElement;

    public static IBinder getOrCreate(Object nfcService) {
        if (nfcService == null) {
            return null;
        }
        NxpNfcAdapterBridge inst = sInstance;
        if (inst != null && inst.mNfcService == nfcService) {
            return inst;
        }
        synchronized (NxpNfcAdapterBridge.class) {
            if (sInstance == null || sInstance.mNfcService != nfcService) {
                sInstance = new NxpNfcAdapterBridge(nfcService);
            }
            return sInstance;
        }
    }

    private NxpNfcAdapterBridge(Object nfcService) {
        mNfcService = nfcService;
        initFields();
    }

    private void initFields() {
        Class<?> cls = mNfcService.getClass();
        fContext = findField(cls, "mContext");
        fDeviceHost = findField(cls, "mDeviceHost");
        fMiNfcAdapter = findField(cls, "mMiNfcAdapter");
        fSecureElement = findField(cls, "mSecureElement");
    }

    private static Field findField(Class<?> cls, String name) {
        Class<?> cur = cls;
        while (cur != null) {
            try {
                Field f = cur.getDeclaredField(name);
                f.setAccessible(true);
                return f;
            } catch (NoSuchFieldException ignored) {
                cur = cur.getSuperclass();
            }
        }
        Log.w(TAG, "Field not found on NfcService: " + name);
        return null;
    }

    private Object getFieldVal(Field f) {
        if (f == null) {
            return null;
        }
        try {
            return f.get(mNfcService);
        } catch (Throwable t) {
            return null;
        }
    }

    private Context getContext() {
        Object o = getFieldVal(fContext);
        return (o instanceof Context) ? (Context) o : null;
    }

    private Object getDeviceHost() {
        return getFieldVal(fDeviceHost);
    }

    private Object getMiNfcAdapter() {
        return getFieldVal(fMiNfcAdapter);
    }

    private Object getSecureElement() {
        return getFieldVal(fSecureElement);
    }

    private void enforceNfcPermission() {
        Context ctx = getContext();
        if (ctx != null) {
            ctx.enforceCallingOrSelfPermission(
                android.Manifest.permission.NFC,
                "NFC permission required for INxpNfcAdapter"
            );
        }
    }

    private static Object invoke(Object target, String name, Class<?>[] types, Object... args) {
        if (target == null) {
            return null;
        }
        try {
            Method m = target.getClass().getMethod(name, types);
            return m.invoke(target, args);
        } catch (NoSuchMethodException e) {
            // Try declared method on class hierarchy if package-private/protected
            Class<?> cur = target.getClass();
            while (cur != null) {
                try {
                    Method m = cur.getDeclaredMethod(name, types);
                    m.setAccessible(true);
                    return m.invoke(target, args);
                } catch (NoSuchMethodException ignored) {
                    cur = cur.getSuperclass();
                } catch (Throwable t) {
                    Log.w(TAG, "invoke " + name + " failed: " + t);
                    return null;
                }
            }
            Log.w(TAG, "Method not found: " + target.getClass().getSimpleName() + "." + name);
            return null;
        } catch (Throwable t) {
            Log.w(TAG, "invoke " + name + " failed: " + t);
            return null;
        }
    }

    private static int asInt(Object o, int fallback) {
        return (o instanceof Number) ? ((Number) o).intValue() : fallback;
    }

    private static boolean asBool(Object o, boolean fallback) {
        return (o instanceof Boolean) ? (Boolean) o : fallback;
    }

    @Override
    protected boolean onTransact(int code, Parcel data, Parcel reply, int flags)
            throws RemoteException {
        if (code == INTERFACE_TRANSACTION) {
            reply.writeString(DESCRIPTOR);
            return true;
        }
        if (code < TX_DEFAULT_ROUTE_SET || code > TX_CHANGE_RF_PARAMS) {
            return super.onTransact(code, data, reply, flags);
        }

        data.enforceInterface(DESCRIPTOR);
        enforceNfcPermission();

        long ident = Binder.clearCallingIdentity();
        try {
            switch (code) {
                case TX_DEFAULT_ROUTE_SET: {
                    int routeLoc = data.readInt();
                    boolean fullPower = data.readBoolean();
                    boolean lowPower = data.readBoolean();
                    boolean noPower = data.readBoolean();
                    data.enforceNoDataAvail();
                    handleDefaultRouteSet(routeLoc, fullPower, lowPower, noPower);
                    reply.writeNoException();
                    return true;
                }
                case TX_MIFARE_DESFIRE_ROUTE_SET: {
                    int routeLoc = data.readInt();
                    boolean fullPower = data.readBoolean();
                    boolean lowPower = data.readBoolean();
                    boolean noPower = data.readBoolean();
                    data.enforceNoDataAvail();
                    handleDesfireRouteSet(routeLoc, fullPower, lowPower, noPower);
                    reply.writeNoException();
                    return true;
                }
                case TX_MIFARE_CLT_ROUTE_SET: {
                    int routeLoc = data.readInt();
                    boolean fullPower = data.readBoolean();
                    boolean lowPower = data.readBoolean();
                    boolean noPower = data.readBoolean();
                    data.enforceNoDataAvail();
                    handleMifareCltRouteSet(routeLoc, fullPower, lowPower, noPower);
                    reply.writeNoException();
                    return true;
                }
                case TX_NFCF_ROUTE_SET: {
                    int routeLoc = data.readInt();
                    boolean fullPower = data.readBoolean();
                    boolean lowPower = data.readBoolean();
                    boolean noPower = data.readBoolean();
                    data.enforceNoDataAvail();
                    handleNfcFRouteSet(routeLoc, fullPower, lowPower, noPower);
                    reply.writeNoException();
                    return true;
                }
                case TX_GET_ACTIVE_SE_LIST: {
                    String pkg = data.readString();
                    data.enforceNoDataAvail();
                    int[] res = handleGetActiveSeList(pkg);
                    reply.writeNoException();
                    reply.writeIntArray(res);
                    return true;
                }
                case TX_GET_EXTRAS_INTERFACE: {
                    reply.writeNoException();
                    reply.writeStrongInterface(null);
                    return true;
                }
                case TX_MPOS_SET_READER_MODE: {
                    String pkg = data.readString();
                    boolean on = data.readBoolean();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "mposSetReaderMode", new Class<?>[]{boolean.class}, on),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_MPOS_GET_READER_MODE: {
                    String pkg = data.readString();
                    data.enforceNoDataAvail();
                    boolean res = asBool(invoke(getDeviceHost(), "mposGetReaderMode", new Class<?>[0]), false);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TX_STOP_POLL: {
                    String pkg = data.readString();
                    int mode = data.readInt();
                    data.enforceNoDataAvail();
                    invoke(getDeviceHost(), "stopPoll", new Class<?>[]{int.class}, mode);
                    reply.writeNoException();
                    return true;
                }
                case TX_CHANGE_DISCOVERY_TECH: {
                    IBinder token = data.readStrongBinder();
                    int pollTech = data.readInt();
                    int listenTech = data.readInt();
                    data.enforceNoDataAvail();
                    invoke(
                        getDeviceHost(),
                        "doChangeDiscoveryTech",
                        new Class<?>[]{int.class, int.class},
                        pollTech,
                        listenTech
                    );
                    reply.writeNoException();
                    return true;
                }
                case TX_START_POLL: {
                    String pkg = data.readString();
                    data.enforceNoDataAvail();
                    invoke(getDeviceHost(), "startPoll", new Class<?>[0]);
                    reply.writeNoException();
                    return true;
                }
                case TX_GET_FW_VERSION: {
                    byte[] ver = handleGetFwVersion();
                    reply.writeNoException();
                    reply.writeByteArray(ver);
                    return true;
                }
                case TX_SET_CONFIG: {
                    String configs = data.readString();
                    String pkg = data.readString();
                    data.enforceNoDataAvail();
                    int res = handleSetConfig(configs);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_SELECT_UICC: {
                    int uiccSlot = data.readInt();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "doselectUicc", new Class<?>[]{int.class}, uiccSlot),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_GET_MAX_AID_ROUTING_TABLE_SIZE: {
                    int sz = asInt(invoke(mNfcService, "getAidRoutingTableSize", new Class<?>[0]), 0);
                    if (sz <= 0) {
                        sz = asInt(invoke(getDeviceHost(), "getAidTableSize", new Class<?>[0]), 0);
                    }
                    reply.writeNoException();
                    reply.writeInt(sz);
                    return true;
                }
                case TX_GET_COMMITTED_AID_ROUTING_TABLE_SIZE: {
                    Object dh = getDeviceHost();
                    int total = asInt(invoke(dh, "getAidTableSize", new Class<?>[0]), 0);
                    int rem = asInt(invoke(dh, "getRemainingAidTableSize", new Class<?>[0]), 0);
                    int committed = Math.max(0, total - rem);
                    reply.writeNoException();
                    reply.writeInt(committed);
                    return true;
                }
                case TX_GET_SELECTED_UICC: {
                    int res = asInt(invoke(getDeviceHost(), "doGetSelectedUicc", new Class<?>[0]), 0);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_ACTIVATE_SE_INTERFACE: {
                    int res = handleActivateSeInterface();
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_DEACTIVATE_SE_INTERFACE: {
                    int res = handleDeactivateSeInterface();
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_SET_FIELD_DETECT_MODE: {
                    boolean mode = data.readBoolean();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "doSetFieldDetectMode", new Class<?>[]{boolean.class}, mode),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_IS_FIELD_DETECT_ENABLED: {
                    boolean res = asBool(invoke(getDeviceHost(), "isFieldDetectEnabled", new Class<?>[0]), false);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TX_DO_WRITE_T4T_DATA: {
                    byte[] fileId = data.createByteArray();
                    byte[] bytes = data.createByteArray();
                    int length = data.readInt();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(
                            getDeviceHost(),
                            "doWriteT4tData",
                            new Class<?>[]{byte[].class, byte[].class, int.class},
                            fileId,
                            bytes,
                            length
                        ),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_DO_READ_T4T_DATA: {
                    byte[] fileId = data.createByteArray();
                    data.enforceNoDataAvail();
                    byte[] res = (byte[]) invoke(
                        getDeviceHost(),
                        "doReadT4tData",
                        new Class<?>[]{byte[].class},
                        (Object) fileId
                    );
                    reply.writeNoException();
                    reply.writeByteArray(res);
                    return true;
                }
                case TX_NFC_SELF_TEST: {
                    int type = data.readInt();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "doNfcSelfTest", new Class<?>[]{int.class}, type),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_CONFIGURE_SECURE_READER: {
                    boolean on = data.readBoolean();
                    String type = data.readString();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(
                            getDeviceHost(),
                            "configureSecureReaderMode",
                            new Class<?>[]{boolean.class, String.class},
                            on,
                            type
                        ),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_START_EXTENDED_FIELD_DETECT: {
                    int mode = data.readInt();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "startExtendedFieldDetectMode", new Class<?>[]{int.class}, mode),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_STOP_EXTENDED_FIELD_DETECT: {
                    int res = asInt(
                        invoke(getDeviceHost(), "stopExtendedFieldDetectMode", new Class<?>[0]),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_START_CARD_EMULATION: {
                    int res = asInt(
                        invoke(getDeviceHost(), "startCardEmulation", new Class<?>[0]),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_START_RSSI_MODE: {
                    int mode = data.readInt();
                    data.enforceNoDataAvail();
                    int res = asInt(
                        invoke(getDeviceHost(), "doStartRssiMode", new Class<?>[]{int.class}, mode),
                        -1
                    );
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_STOP_RSSI_MODE: {
                    int res = asInt(invoke(getDeviceHost(), "doStopRssiMode", new Class<?>[0]), -1);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TX_IS_RSSI_ENABLED: {
                    boolean res = asBool(invoke(getDeviceHost(), "isRssiEnabled", new Class<?>[0]), false);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TX_SET_LISTEN_TECH_MASK: {
                    int mask = data.readInt();
                    int enableOverride = data.readInt();
                    data.enforceNoDataAvail();
                    handleSetListenTechMask(mask, enableOverride);
                    reply.writeNoException();
                    return true;
                }
                case TX_GET_DEFAULT_AID_ROUTE_LOC_MZ: {
                    int route = asInt(invoke(mNfcService, "getDefaultSeSetting", new Class<?>[0]), 1);
                    reply.writeNoException();
                    reply.writeInt(route);
                    return true;
                }
                case TX_CHANGE_RF_PARAMS: {
                    byte[] params = data.createByteArray();
                    boolean isEnable = data.readBoolean();
                    data.enforceNoDataAvail();
                    int res = (params != null && params.length >= 4) ? 0 : -1;
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                default:
                    return super.onTransact(code, data, reply, flags);
            }
        } finally {
            Binder.restoreCallingIdentity(ident);
        }
    }

    private void handleDefaultRouteSet(
            int routeLoc, boolean fullPower, boolean lowPower, boolean noPower) {
        if (routeLoc == 3) {
            return;
        }
        Object mi = getMiNfcAdapter();
        if (mi != null) {
            invoke(mi, "setSeRouting", new Class<?>[]{int.class}, routeLoc);
            return;
        }
        invoke(mNfcService, "setDefaultWallet", new Class<?>[]{int.class}, routeLoc);
        invoke(mNfcService, "commitRouting", new Class<?>[]{boolean.class}, false);
    }

    private void handleDesfireRouteSet(
            int routeLoc, boolean fullPower, boolean lowPower, boolean noPower) {
        if (routeLoc == 3) {
            return;
        }
        invoke(mNfcService, "setIsoDepProtocolRoute", new Class<?>[]{int.class}, routeLoc);
        invoke(mNfcService, "commitRouting", new Class<?>[]{boolean.class}, false);
    }

    private void handleMifareCltRouteSet(
            int routeLoc, boolean fullPower, boolean lowPower, boolean noPower) {
        if (routeLoc == 3) {
            return;
        }
        int power = (fullPower ? 0x01 : 0) | (lowPower ? 0x02 : 0) | (noPower ? 0x04 : 0);
        if (power == 0) {
            power = 0x01;
        }
        invoke(
            mNfcService,
            "setTechnologyABFRoute",
            new Class<?>[]{int.class, int.class},
            routeLoc,
            power
        );
        invoke(mNfcService, "commitRouting", new Class<?>[]{boolean.class}, false);
    }

    private void handleNfcFRouteSet(
            int routeLoc, boolean fullPower, boolean lowPower, boolean noPower) {
        if (routeLoc == 3) {
            return;
        }
        invoke(mNfcService, "setSystemCodeRoute", new Class<?>[]{int.class}, routeLoc);
        invoke(mNfcService, "commitRouting", new Class<?>[]{boolean.class}, false);
    }

    @SuppressWarnings("unchecked")
    private int[] handleGetActiveSeList(String pkg) {
        Object dh = getDeviceHost();
        Object mapObj = invoke(dh, "dofetchActiveNfceeList", new Class<?>[0]);
        if (mapObj instanceof Map) {
            Map<String, Integer> map = (Map<String, Integer>) mapObj;
            ArrayList<Integer> out = new ArrayList<>();
            for (String key : map.keySet()) {
                if (key == null) {
                    continue;
                }
                if (key.startsWith("eSE")) {
                    out.add(1);
                } else if (key.startsWith("SIM1")) {
                    out.add(2);
                } else if (key.startsWith("SIM2")) {
                    out.add(4);
                }
            }
            if (!out.isEmpty()) {
                int[] arr = new int[out.size()];
                for (int i = 0; i < out.size(); i++) {
                    arr[i] = out.get(i);
                }
                return arr;
            }
        }
        return new int[]{1};
    }

    private byte[] handleGetFwVersion() {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method get = sp.getMethod("get", String.class, String.class);
            String ver = (String) get.invoke(null, "vendor.qti.nfc.fwver", "");
            if (ver != null && !ver.isEmpty()) {
                String[] parts = ver.trim().split("\\.");
                if (parts.length >= 3) {
                    return new byte[]{
                        (byte) (Integer.parseInt(parts[0], 16) & 0xff),
                        (byte) (Integer.parseInt(parts[1], 16) & 0xff),
                        (byte) (Integer.parseInt(parts[2], 16) & 0xff),
                    };
                }
            }
        } catch (Throwable t) {
            Log.w(TAG, "Failed to parse vendor.qti.nfc.fwver: " + t);
        }
        return new byte[]{0x01, 0x10, 0x68};
    }

    private int handleSetConfig(String configs) {
        return asInt(
            invoke(getDeviceHost(), "setTransitConfig", new Class<?>[]{String.class}, configs),
            -1
        );
    }

    private int handleActivateSeInterface() {
        Object se = getSecureElement();
        if (se != null) {
            return asInt(invoke(se, "activateSeInterface", new Class<?>[0]), -1);
        }
        return -1;
    }

    private int handleDeactivateSeInterface() {
        Object se = getSecureElement();
        if (se != null) {
            return asInt(invoke(se, "deactivateSeInterface", new Class<?>[0]), -1);
        }
        return -1;
    }

    private void handleSetListenTechMask(int mask, int enableOverride) {
        Object mi = getMiNfcAdapter();
        int listenBits;
        if (enableOverride == 0) {
            listenBits = 0x07;
        } else {
            // Flyme setTypeABFMask bit layout (com.meizu.mznfcpay.nfc.c0):
            //   bit 2 (0x04) = Type A, bit 1 (0x02) = Type B, bit 0 (0x01) = Type F.
            // Android / HyperOS NfcAdapter.FLAG_LISTEN_NFC_PASSIVE_* layout:
            //   bit 0 (0x01) = Type A, bit 1 (0x02) = Type B, bit 2 (0x04) = Type F.
            listenBits = (((mask & 0x04) != 0) ? 0x01 : 0)
                       | (((mask & 0x02) != 0) ? 0x02 : 0)
                       | (((mask & 0x01) != 0) ? 0x04 : 0);
        }
        if (mi != null) {
            invoke(mi, "setDiscoveryTech", new Class<?>[]{int.class, int.class}, 1, listenBits);
            return;
        }
        Object dh = getDeviceHost();
        if (enableOverride == 0) {
            invoke(dh, "resetDiscoveryTech", new Class<?>[0]);
        } else {
            invoke(dh, "setDiscoveryTech", new Class<?>[]{int.class, int.class}, -1, listenBits);
        }
    }
}
