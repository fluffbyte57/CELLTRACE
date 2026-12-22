package com.cellscope.link;

import android.Manifest;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationManager;
import android.net.wifi.WifiInfo;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.SystemClock;
import android.provider.Settings;
import android.telephony.CellIdentityLte;
import android.telephony.CellIdentityNr;
import android.telephony.CellInfo;
import android.telephony.CellInfoLte;
import android.telephony.CellInfoNr;
import android.telephony.CellSignalStrengthLte;
import android.telephony.CellSignalStrengthNr;
import android.telephony.TelephonyManager;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Gathers what this phone knows about where it is and which cells it hears. Never reads IMEI, IMSI, SIM or phone number. */
final class Report {
    private static final int NONE = CellInfo.UNAVAILABLE;

    /** FULL goes over Wi-Fi, SHORT by text or Bluetooth. */
    enum Size { FULL, SHORT }

    /** Blocks for up to about `wait` plus 2 seconds, so call it off the main thread. */
    static String build(Context c, String code, String why, Size size, long wait) {
        long start = SystemClock.elapsedRealtime();
        List<String> lines = new ArrayList<>();
        lines.add("CellScope " + code);
        AtomicReference<List<CellInfo>> cells = new AtomicReference<>();
        CountDownLatch done = requestCells(c, cells);

        Location l = location(c, wait);
        if (l != null) {
            put(lines, "lat", String.format(Locale.ROOT, "%.6f", l.getLatitude()));
            put(lines, "lon", String.format(Locale.ROOT, "%.6f", l.getLongitude()));
            if (l.hasAccuracy()) put(lines, "acc", Math.round(l.getAccuracy()));
            put(lines, "age", age(l) / 1000);
        }
        put(lines, "sent", System.currentTimeMillis() / 1000);
        put(lines, "why", why);
        put(lines, "boots", Settings.Global.getInt(c.getContentResolver(), Settings.Global.BOOT_COUNT, 0));
        put(lines, "boot", (System.currentTimeMillis() - SystemClock.elapsedRealtime()) / 1000);
        put(lines, "sim", sim(c));
        await(done, Math.max(500, wait + 2000 - (SystemClock.elapsedRealtime() - start)));
        cells(c, cells.get(), lines, size == Size.SHORT ? 3 : 12);
        battery(c, lines);
        if (size == Size.FULL) {
            put(lines, "model", Build.MANUFACTURER + " " + Build.MODEL + ", Android " + Build.VERSION.RELEASE);
            put(lines, "wifi", wifi(c));
        }
        return String.join("\n", lines);
    }

    private static void put(List<String> lines, String key, Object value) {
        // One line per value: a network name must not be able to add lines of its own.
        if (value != null) lines.add(key + ": " + value.toString().replaceAll("\\p{Cntrl}", " ").trim());
    }

    private static boolean may(Context c, String permission) { return c.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED; }

    private static boolean await(CountDownLatch l, long ms) {
        try { return l.await(ms, TimeUnit.MILLISECONDS); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return false; }
    }

    // Location

    private static long age(Location l) { return Math.max(0, (SystemClock.elapsedRealtimeNanos() - l.getElapsedRealtimeNanos()) / 1_000_000); }

    private static Location location(Context c, long wait) {
        LocationManager m = c.getSystemService(LocationManager.class);
        if (m == null || !may(c, Manifest.permission.ACCESS_FINE_LOCATION)) return null;
        Location best = null;
        try {
            for (String p : m.getProviders(true)) {
                Location l = m.getLastKnownLocation(p);
                if (l != null && (best == null || age(l) < age(best))) best = l;
            }
            if (best != null && age(best) < 20_000 && best.getAccuracy() < 50) return best;
            // GPS is slow or blind indoors and Wi-Fi positioning is quick but rough, so all are asked at once.
            List<String> providers = providers(m);
            List<Location> fresh = Collections.synchronizedList(new ArrayList<>());
            CountDownLatch done = new CountDownLatch(providers.size());
            CancellationSignal stop = new CancellationSignal();
            for (String p : providers) m.getCurrentLocation(p, stop, Runnable::run, l -> { if (l != null) fresh.add(l); done.countDown(); });
            await(done, wait);
            stop.cancel();
            Location sharpest = null;
            synchronized (fresh) { for (Location l : fresh) if (sharpest == null || l.getAccuracy() < sharpest.getAccuracy()) sharpest = l; }
            if (sharpest != null) return sharpest;
        } catch (SecurityException | IllegalArgumentException e) { return best; }
        return best;
    }

    /** The usable sources of position, for this and for the live view. */
    static List<String> providers(LocationManager m) {
        List<String> on = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31 && m.isProviderEnabled(LocationManager.FUSED_PROVIDER)) on.add(LocationManager.FUSED_PROVIDER);
        for (String p : new String[]{LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER}) if (m.isProviderEnabled(p)) on.add(p);
        return on;
    }

    // Cells

    private static CountDownLatch requestCells(Context c, AtomicReference<List<CellInfo>> out) {
        CountDownLatch done = new CountDownLatch(1);
        TelephonyManager t = c.getSystemService(TelephonyManager.class);
        if (t == null || !may(c, Manifest.permission.ACCESS_FINE_LOCATION)) { done.countDown(); return done; }
        try {
            t.requestCellInfoUpdate(Runnable::run, new TelephonyManager.CellInfoCallback() {
                @Override public void onCellInfo(List<CellInfo> list) { out.set(list); done.countDown(); }
                @Override public void onError(int code, Throwable e) {
                    try { out.set(t.getAllCellInfo()); } catch (RuntimeException ignored) { }
                    done.countDown();
                }
            });
        } catch (RuntimeException e) { done.countDown(); }
        return done;
    }

    private static void cells(Context c, List<CellInfo> list, List<String> lines, int neighbours) {
        TelephonyManager t = c.getSystemService(TelephonyManager.class);
        if (t != null) {
            String name = t.getNetworkOperatorName();
            if (name != null && !name.isEmpty()) put(lines, "carrier", name);
        }
        if (list == null) return;
        CellInfo serving = null;
        boolean hasNR = false;
        for (CellInfo i : list) {
            if (i.isRegistered() && (serving == null || i.getCellConnectionStatus() == CellInfo.CONNECTION_PRIMARY_SERVING)) serving = i;
            if (i instanceof CellInfoNr && i.getCellConnectionStatus() == CellInfo.CONNECTION_SECONDARY_SERVING) hasNR = true;
        }
        if (serving == null) {
            // Without a SIM the phone still hears cells. The strongest one that names itself says where the phone is.
            for (CellInfo i : list) if (named(i) && (serving == null || strength(i) > strength(serving))) serving = i;
            if (serving != null) put(lines, "svc", "none");
        }
        if (serving instanceof CellInfoLte) {
            CellIdentityLte id = ((CellInfoLte) serving).getCellIdentity();
            CellSignalStrengthLte s = ((CellInfoLte) serving).getCellSignalStrength();
            put(lines, "radio", hasNR ? "LTE with 5G" : "LTE");
            network(lines, id.getMccString(), id.getMncString());
            number(lines, "cell", id.getCi());
            number(lines, "tac", id.getTac());
            number(lines, "pci", id.getPci());
            number(lines, "arfcn", id.getEarfcn());
            if (id.getBands().length > 0) put(lines, "band", "B" + id.getBands()[0]);
            number(lines, "rsrp", s.getRsrp());
            number(lines, "rsrq", s.getRsrq());
            number(lines, "sinr", s.getRssnr());
            number(lines, "ta", s.getTimingAdvance());
        } else if (serving instanceof CellInfoNr) {
            CellIdentityNr id = (CellIdentityNr) ((CellInfoNr) serving).getCellIdentity();
            CellSignalStrengthNr s = (CellSignalStrengthNr) ((CellInfoNr) serving).getCellSignalStrength();
            put(lines, "radio", "5G");
            network(lines, id.getMccString(), id.getMncString());
            if (id.getNci() != CellInfo.UNAVAILABLE_LONG) put(lines, "cell", id.getNci());
            number(lines, "tac", id.getTac());
            number(lines, "pci", id.getPci());
            number(lines, "arfcn", id.getNrarfcn());
            if (id.getBands().length > 0) put(lines, "band", "n" + id.getBands()[0]);
            number(lines, "rsrp", s.getSsRsrp());
            number(lines, "rsrq", s.getSsRsrq());
            number(lines, "sinr", s.getSsSinr());
        }
        StringBuilder near = new StringBuilder();
        for (CellInfo i : list) {
            if (i == serving || neighbours == 0) continue;
            int pci, arfcn, rsrp;
            if (i instanceof CellInfoLte) {
                CellInfoLte n = (CellInfoLte) i;
                pci = n.getCellIdentity().getPci(); arfcn = n.getCellIdentity().getEarfcn(); rsrp = n.getCellSignalStrength().getRsrp();
            } else if (i instanceof CellInfoNr) {
                pci = ((CellIdentityNr) i.getCellIdentity()).getPci(); arfcn = ((CellIdentityNr) i.getCellIdentity()).getNrarfcn();
                rsrp = ((CellSignalStrengthNr) i.getCellSignalStrength()).getSsRsrp();
            } else continue;
            if (pci == NONE || rsrp == NONE) continue;
            near.append(near.length() > 0 ? ";" : "").append(pci).append('/').append(arfcn == NONE ? "" : arfcn).append('/').append(rsrp);
            neighbours--;
        }
        if (near.length() > 0) put(lines, "near", near);
    }

    /** Whether any slot has a working SIM. Nothing on the SIM is read. */
    private static String sim(Context c) {
        TelephonyManager t = c.getSystemService(TelephonyManager.class);
        try {
            for (int slot = 0; t != null && slot < Math.max(1, t.getActiveModemCount()); slot++) if (t.getSimState(slot) == TelephonyManager.SIM_STATE_READY) return "ready";
        } catch (RuntimeException e) { Journal.add("SIM state unknown", e); return null; }
        return "none";
    }

    private static boolean named(CellInfo i) {
        if (i instanceof CellInfoLte) { int ci = ((CellInfoLte) i).getCellIdentity().getCi(); return ci != NONE && ci > 0; }
        if (i instanceof CellInfoNr) { long nci = ((CellIdentityNr) i.getCellIdentity()).getNci(); return nci != CellInfo.UNAVAILABLE_LONG && nci > 0; }
        return false;
    }

    private static int strength(CellInfo i) {
        int s = i instanceof CellInfoLte ? ((CellInfoLte) i).getCellSignalStrength().getRsrp() : ((CellSignalStrengthNr) i.getCellSignalStrength()).getSsRsrp();
        return s == NONE ? Integer.MIN_VALUE : s;
    }

    private static void number(List<String> lines, String key, int v) { if (v != NONE) put(lines, key, v); }
    private static void network(List<String> lines, String mcc, String mnc) { if (mcc != null && mnc != null) put(lines, "net", mcc + "-" + mnc); }

    // The rest

    private static void battery(Context c, List<String> lines) {
        Intent i = c.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (i == null) return;
        int level = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1), scale = i.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
        if (level >= 0 && scale > 0) put(lines, "battery", level * 100 / scale + "%" + (i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0 ? ", charging" : ""));
    }

    @SuppressWarnings("deprecation")
    static String wifi(Context c) {
        WifiManager m = c.getSystemService(WifiManager.class);
        WifiInfo i = m == null ? null : m.getConnectionInfo();
        if (i == null || i.getNetworkId() == -1 && WifiManager.UNKNOWN_SSID.equals(i.getSSID())) return null;
        String name = i.getSSID().replaceAll("^\"|\"$", "");
        return (WifiManager.UNKNOWN_SSID.equals(name) ? "Connected" : name) + ", " + i.getRssi() + " dBm, " + i.getFrequency() + " MHz";
    }

    private Report() {}
}
