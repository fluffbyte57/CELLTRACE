package com.cellscope.link;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.Context;
import android.os.ParcelUuid;
import java.io.ByteArrayOutputStream;
import java.util.Arrays;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.concurrent.RejectedExecutionException;
import java.util.function.Supplier;
import javax.crypto.spec.SecretKeySpec;

/**
 * Lets the paired iPhone find this phone and read a short report over Bluetooth, even when the two share no network.
 * The iPhone reads HELLO, writes a sealed question to ASK, then reads the sealed ANSWER. Without the pairing code
 * a stranger can only see that the service exists.
 */
@SuppressLint("MissingPermission")
final class BluetoothLink extends BluetoothGattServerCallback {
    static final int LIMIT = 512;
    static final UUID SERVICE = id("001"), HELLO = id("002"), ASK = id("003"), ANSWER = id("004");
    private static UUID id(String end) { return UUID.fromString("6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE" + end); }

    private static final class Talk { byte[] hello, answer; ByteArrayOutputStream parts; }

    private final Context context;
    private final SecretKeySpec key;
    private final Executor work;
    private final Supplier<String> brief;
    private final Map<String, Talk> talks = new ConcurrentHashMap<>();
    private BluetoothGattServer server;
    private AdvertiseCallback beacon;

    BluetoothLink(Context context, SecretKeySpec key, Executor work, Supplier<String> brief) {
        this.context = context;
        this.key = key;
        this.work = work;
        this.brief = brief;
    }

    private BluetoothManager manager() { return context.getSystemService(BluetoothManager.class); }

    synchronized void start() {
        stop();
        BluetoothAdapter a = manager() == null ? null : manager().getAdapter();
        if (a == null || !a.isEnabled()) return;
        try {
            server = manager().openGattServer(context, this);
            if (server != null) {
                BluetoothGattService s = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
                s.addCharacteristic(new BluetoothGattCharacteristic(HELLO, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ));
                s.addCharacteristic(new BluetoothGattCharacteristic(ASK, BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE));
                s.addCharacteristic(new BluetoothGattCharacteristic(ANSWER, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ));
                server.addService(s);
            }
        } catch (RuntimeException e) { Journal.add("Bluetooth reports are off", e); }
        try {
            BluetoothLeAdvertiser v = a.getBluetoothLeAdvertiser();
            if (v == null) return;
            beacon = new AdvertiseCallback() {
                @Override public void onStartFailure(int code) { Journal.add("Bluetooth beacon failed with " + code); }
            };
            v.startAdvertising(new AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH).setConnectable(server != null).build(),
                    new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(SERVICE)).setIncludeTxPowerLevel(true).build(), beacon);
        } catch (RuntimeException e) { Journal.add("Bluetooth beacon is off", e); }
    }

    synchronized void stop() {
        try {
            BluetoothAdapter a = manager() == null ? null : manager().getAdapter();
            BluetoothLeAdvertiser v = a == null ? null : a.getBluetoothLeAdvertiser();
            if (v != null && beacon != null) v.stopAdvertising(beacon);
        } catch (RuntimeException ignored) { }
        try { if (server != null) server.close(); } catch (RuntimeException ignored) { }
        beacon = null;
        server = null;
        talks.clear();
    }

    private void respond(BluetoothDevice d, int request, int status, int offset, byte[] value) {
        BluetoothGattServer s;
        synchronized (this) { s = server; }
        try { if (s != null) s.sendResponse(d, request, status, offset, value); } catch (RuntimeException e) { Journal.add("Bluetooth reply failed", e); }
    }

    private Talk talk(BluetoothDevice d) { return talks.computeIfAbsent(d.getAddress(), k -> new Talk()); }

    @Override public void onConnectionStateChange(BluetoothDevice d, int status, int state) {
        if (state == BluetoothProfile.STATE_DISCONNECTED) talks.remove(d.getAddress());
    }

    @Override public void onCharacteristicReadRequest(BluetoothDevice d, int request, int offset, BluetoothGattCharacteristic c) {
        Talk t = talk(d);
        byte[] value;
        synchronized (t) {
            if (HELLO.equals(c.getUuid())) {
                if (offset == 0) t.hello = Secure.random(Secure.HELLO);
                value = t.hello;
            } else value = ANSWER.equals(c.getUuid()) ? t.answer : null;
        }
        if (value == null) respond(d, request, BluetoothGatt.GATT_FAILURE, offset, null);
        else if (offset > value.length) respond(d, request, BluetoothGatt.GATT_INVALID_OFFSET, offset, null);
        // Android sends as much as fits. The iPhone asks again from there.
        else respond(d, request, BluetoothGatt.GATT_SUCCESS, offset, Arrays.copyOfRange(value, offset, value.length));
    }

    @Override public void onCharacteristicWriteRequest(BluetoothDevice d, int request, BluetoothGattCharacteristic c, boolean prepared,
                                                       boolean needsResponse, int offset, byte[] value) {
        if (!needsResponse) return;
        if (!ASK.equals(c.getUuid()) || value == null) { respond(d, request, BluetoothGatt.GATT_FAILURE, offset, null); return; }
        if (!prepared) { answer(d, request, value); return; }
        // With a small packet size the question arrives in pieces.
        Talk t = talk(d);
        boolean fits;
        synchronized (t) {
            if (offset == 0) t.parts = new ByteArrayOutputStream();
            fits = t.parts != null && t.parts.size() == offset && offset + value.length <= LIMIT;
            if (fits) t.parts.write(value, 0, value.length); else t.parts = null;
        }
        respond(d, request, fits ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_INVALID_OFFSET, offset, value);
    }

    @Override public void onExecuteWrite(BluetoothDevice d, int request, boolean execute) {
        Talk t = talk(d);
        byte[] ask;
        synchronized (t) {
            ask = t.parts == null ? null : t.parts.toByteArray();
            t.parts = null;
        }
        if (!execute) respond(d, request, BluetoothGatt.GATT_SUCCESS, 0, null);
        else if (ask == null) respond(d, request, BluetoothGatt.GATT_FAILURE, 0, null);
        else answer(d, request, ask);
    }

    /** The write is confirmed only once the answer is ready to be read. */
    private void answer(BluetoothDevice d, int request, byte[] ask) {
        Talk t = talk(d);
        byte[] hello;
        synchronized (t) {
            hello = t.hello;
            t.hello = null;
            t.answer = null;
        }
        if (hello == null) { respond(d, request, BluetoothGatt.GATT_FAILURE, 0, null); return; }
        try {
            work.execute(() -> {
                int status = BluetoothGatt.GATT_FAILURE;
                try {
                    if ("brief".equals(Secure.open(key, ask, Secure.label("ask"), hello))) {
                        byte[] box = Secure.seal(key, fit(brief.get(), LIMIT - Secure.NONCE - 16), Secure.random(Secure.NONCE), Secure.label("answer"), hello, Secure.nonceOf(ask));
                        synchronized (t) { t.answer = box; }
                        status = BluetoothGatt.GATT_SUCCESS;
                    }
                } catch (Exception e) { Journal.add("A Bluetooth request was refused", e); }
                respond(d, request, status, 0, null);
            });
        } catch (RejectedExecutionException e) { respond(d, request, BluetoothGatt.GATT_FAILURE, 0, null); }
    }

    /** Drops the least useful lines until the report fits in one Bluetooth value. */
    static String fit(String report, int limit) {
        for (String key : new String[]{"near", "why", "carrier"}) {
            if (length(report) <= limit) return report;
            report = report.replaceAll("\n" + key + ": [^\n]*", "");
        }
        while (length(report) > limit) report = report.substring(0, Math.max(0, report.lastIndexOf('\n')));
        return report;
    }

    private static int length(String s) { return s.getBytes(java.nio.charset.StandardCharsets.UTF_8).length; }
}
