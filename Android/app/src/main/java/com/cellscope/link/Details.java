package com.cellscope.link;

import android.annotation.SuppressLint;
import android.app.ActivityManager;
import android.bluetooth.BluetoothManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.hardware.Sensor;
import android.hardware.SensorManager;
import android.hardware.display.DisplayManager;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.RouteInfo;
import android.net.wifi.ScanResult;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Environment;
import android.os.StatFs;
import android.os.SystemClock;
import android.provider.Settings.Global;
import android.provider.Settings.Secure;
import android.view.Display;
import java.net.InetAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.TreeSet;

/**
 * Everything this phone can say about itself, except what must never leave it: IMEI, IMSI, SIM details, phone number,
 * accounts and passwords are not read at all.
 */
final class Details {
    private static final int LIMIT = 1_500_000;

    private interface Part { void add() throws Exception; }

    private final Context c;
    private final List<String> lines = new ArrayList<>();

    private Details(Context c) { this.c = c; }

    static String build(Context c) {
        Details d = new Details(c);
        // Asked once, because each root request can show a prompt.
        String root = Shell.root(c, 15_000, "echo \"serial=$(getprop ro.serialno)\"\necho \"wifi=$(cat /sys/class/net/wlan0/address)\"\n"
                + "echo \"bluetooth=$(settings get secure bluetooth_address)\"\npm list packages -3");
        d.part("Phone", () -> d.phone(root));
        d.part("Android", d::android);
        d.part("Battery", d::battery);
        d.part("Memory", d::memory);
        d.part("Network", () -> d.network(root));
        d.part("Nearby Wi-Fi", d::nearby);
        d.part("Screens", d::screens);
        d.part("Sensors", d::sensors);
        d.part("Installed apps", () -> d.apps(root));
        return Redact.clean(tail(String.join("\n", d.lines), LIMIT));
    }

    /** The newest part of a log that fits, starting at a whole line. */
    static String tail(String s, int limit) {
        byte[] b = s.getBytes(StandardCharsets.UTF_8);
        if (b.length <= limit) return s;
        String t = new String(b, b.length - limit, limit, StandardCharsets.UTF_8);
        return t.substring(t.indexOf('\n') + 1);
    }

    static String logs(Context c) {
        String system = Shell.root(c, 15_000, "logcat -d -t 3000\necho '# Kernel'\ndmesg | tail -n 500");
        if (system != null) return "System logs, read with root\n" + tail(system, LIMIT);
        String why = Settings.root(c) ? "Root was refused or did not answer." : "Root is switched off.";
        String own = Shell.run(5000, "logcat", "-d", "-t", "1000");
        return "This app's own log only. " + why + "\n" + tail(Redact.clean(Journal.text()) + "\n# Android log for this app\n" + (own == null ? "" : own), LIMIT);
    }

    private void part(String title, Part p) {
        lines.add("# " + title);
        // One refused or missing value must not cost the rest.
        try { p.add(); } catch (Exception e) { Journal.add(title + " incomplete", e); }
    }

    private void put(String key, Object value) {
        if (value == null) return;
        String s = value.toString().replaceAll("\\p{Cntrl}", " ").trim();
        if (!s.isEmpty() && !Build.UNKNOWN.equals(s)) lines.add(key + ": " + s);
    }

    private static String rooted(String output, String key) {
        if (output == null) return null;
        for (String l : output.split("\n")) if (l.startsWith(key + "=")) return l.substring(key.length() + 1).equals("null") ? null : l.substring(key.length() + 1);
        return null;
    }

    private void phone(String root) {
        put("Name", Global.getString(c.getContentResolver(), Global.DEVICE_NAME));
        put("Manufacturer", Build.MANUFACTURER);
        put("Brand", Build.BRAND);
        put("Model", Build.MODEL);
        put("Device", Build.DEVICE);
        put("Product", Build.PRODUCT);
        put("Board", Build.BOARD);
        put("Hardware", Build.HARDWARE);
        if (Build.VERSION.SDK_INT >= 31) put("Chip", Build.SOC_MANUFACTURER + " " + Build.SOC_MODEL);
        put("Processor types", String.join(", ", Build.SUPPORTED_ABIS));
        put("Processor cores", Runtime.getRuntime().availableProcessors());
        put("Serial number", rooted(root, "serial"));
    }

    @SuppressLint("HardwareIds")
    private void android() {
        put("Version", Build.VERSION.RELEASE + ", API " + Build.VERSION.SDK_INT);
        put("Security patch", Build.VERSION.SECURITY_PATCH);
        put("Build", Build.DISPLAY);
        put("Fingerprint", Build.FINGERPRINT);
        put("Build tags", Build.TAGS);
        put("Bootloader", Build.BOOTLOADER);
        put("Modem firmware", Build.getRadioVersion());
        put("Kernel", System.getProperty("os.version"));
        put("Android ID", Secure.getString(c.getContentResolver(), Secure.ANDROID_ID));
        put("Times started", Global.getInt(c.getContentResolver(), Global.BOOT_COUNT, 0));
        long s = SystemClock.elapsedRealtime() / 1000;
        put("Running for", s / 86400 + " d " + s / 3600 % 24 + " h " + s / 60 % 60 + " min");
    }

    private void battery() {
        Intent i = c.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (i == null) return;
        int level = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1), scale = i.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
        if (level >= 0 && scale > 0) put("Charge", level * 100 / scale + "%");
        put("Plugged in", i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0 ? "yes" : "no");
        String[] health = {null, null, "good", "overheating", "dead", "over voltage", "failed", "cold"};
        int h = i.getIntExtra(BatteryManager.EXTRA_HEALTH, 0);
        if (h >= 0 && h < health.length) put("Health", health[h]);
        int t = i.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0), v = i.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0);
        if (t != 0) put("Temperature", String.format(Locale.ROOT, "%.1f °C", t / 10.0));
        if (v > 0) put("Voltage", v + " mV");
        put("Type", i.getStringExtra(BatteryManager.EXTRA_TECHNOLOGY));
        if (Build.VERSION.SDK_INT >= 34) { int n = i.getIntExtra(BatteryManager.EXTRA_CYCLE_COUNT, -1); if (n > 0) put("Charge cycles", n); }
    }

    private void memory() {
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        c.getSystemService(ActivityManager.class).getMemoryInfo(m);
        put("RAM", size(m.availMem) + " free of " + size(m.totalMem));
        StatFs f = new StatFs(Environment.getDataDirectory().getPath());
        put("Storage", size(f.getAvailableBytes()) + " free of " + size(f.getTotalBytes()));
    }

    private static String size(long b) { return String.format(Locale.ROOT, "%.1f GB", b / 1e9); }

    @SuppressLint("MissingPermission")
    private void network(String root) throws Exception {
        put("Wi-Fi", Report.wifi(c));
        put("Wi-Fi MAC", rooted(root, "wifi"));
        put("Bluetooth MAC", rooted(root, "bluetooth"));
        for (NetworkInterface n : Collections.list(NetworkInterface.getNetworkInterfaces())) {
            if (!n.isUp() || n.isLoopback()) continue;
            List<String> a = new ArrayList<>();
            for (InterfaceAddress i : n.getInterfaceAddresses()) a.add(address(i.getAddress()));
            if (!a.isEmpty()) put("Address, " + n.getName(), String.join(", ", a));
        }
        ConnectivityManager m = c.getSystemService(ConnectivityManager.class);
        LinkProperties p = m.getLinkProperties(m.getActiveNetwork());
        if (p != null) {
            for (RouteInfo r : p.getRoutes()) if (r.isDefaultRoute() && r.getGateway() != null && !r.getGateway().isAnyLocalAddress()) { put("Gateway", address(r.getGateway())); break; }
            List<String> dns = new ArrayList<>();
            for (InetAddress d : p.getDnsServers()) dns.add(address(d));
            put("DNS", String.join(", ", dns));
        }
        // Last, because it is the one that can be refused.
        put("Bluetooth name", c.getSystemService(BluetoothManager.class).getAdapter().getName());
    }

    private static String address(InetAddress a) { return a.getHostAddress().replaceAll("%.*", ""); }

    @SuppressLint("MissingPermission")
    @SuppressWarnings("deprecation")
    private void nearby() {
        List<ScanResult> found = new ArrayList<>(c.getSystemService(WifiManager.class).getScanResults());
        found.sort((a, b) -> b.level - a.level);
        int i = 0;
        for (ScanResult r : found) {
            if (++i > 60) break;
            put("Network " + i, (r.SSID == null || r.SSID.isEmpty() ? "Hidden" : r.SSID) + ", " + r.BSSID + ", " + r.level + " dBm, " + r.frequency + " MHz");
        }
    }

    private void screens() {
        for (Display d : c.getSystemService(DisplayManager.class).getDisplays()) {
            Display.Mode m = d.getMode();
            put("Screen " + (d.getDisplayId() + 1), d.getName() + ", " + m.getPhysicalWidth() + " × " + m.getPhysicalHeight() + ", " + Math.round(m.getRefreshRate()) + " Hz");
        }
    }

    private void sensors() {
        TreeSet<String> names = new TreeSet<>();
        for (Sensor s : c.getSystemService(SensorManager.class).getSensorList(Sensor.TYPE_ALL)) names.add(s.getName() + ", " + s.getVendor());
        int i = 0;
        for (String n : names) put("Sensor " + ++i, n);
    }

    private void apps(String root) {
        TreeSet<String> names = new TreeSet<>();
        if (root != null) for (String l : root.split("\n")) if (l.startsWith("package:")) names.add(l.substring(8).trim());
        int i = 0;
        for (String n : names) put("App " + ++i, n);
        if (names.isEmpty()) put("Note", Settings.root(c) ? "Root was refused or did not answer" : "Needs root, which is switched off");
    }
}
