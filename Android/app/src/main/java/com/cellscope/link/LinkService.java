package com.cellscope.link;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.location.LocationListener;
import android.location.LocationManager;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.MediaPlayer;
import android.media.RingtoneManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelUuid;
import android.os.SystemClock;
import android.telephony.SmsManager;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.GeneralSecurityException;
import java.text.DateFormat;
import java.util.Date;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import javax.crypto.spec.SecretKeySpec;

/**
 * Shares this phone with the paired iPhone while a notification is showing. The notification is required:
 * the owner, or anyone holding the phone, can always see that it is sharing, and stop it.
 */
public class LinkService extends Service {
    static final String STOP = "stop", QUIET = "quiet";
    /** The iPhone app knows this ID, so it can point towards this phone. */
    static final ParcelUuid BEACON = ParcelUuid.fromString("6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE001");
    private static final long TEXT_GAP = 10 * 60_000, RING_TIME = 60_000;

    static LinkService running;

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService work = Executors.newFixedThreadPool(4);
    private ServerSocket server;
    private NsdManager.RegistrationListener advert;
    private ConnectivityManager.NetworkCallback cellular;
    private AdvertiseCallback beacon;
    private final LocationListener watching = l -> { };
    private final Runnable idle = this::stopWatching;
    private boolean isWatching;
    private MediaPlayer player;
    private int oldVolume = -1;
    private long started, lastText = -TEXT_GAP;
    private String code = "", status = "Sharing with your iPhone";

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int id) {
        String action = intent == null ? null : intent.getAction();
        if (STOP.equals(action)) { Settings.setActive(this, false); stopSelf(); return START_NOT_STICKY; }
        if (QUIET.equals(action)) { quiet(); return START_STICKY; }
        if (running == this) return START_STICKY;
        code = Settings.code(this);
        try {
            getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("link", "Sharing", NotificationManager.IMPORTANCE_LOW));
            startForeground(1, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION);
        } catch (RuntimeException e) {
            // Android refuses a location service started in the background without "Allow all the time".
            stopSelf();
            return START_NOT_STICKY;
        }
        if (code.isEmpty()) { stopSelf(); return START_NOT_STICKY; }
        running = this;
        started = SystemClock.elapsedRealtime();
        Settings.setActive(this, true);
        work.execute(this::serve);
        watchCellular();
        startBeacon();
        return START_STICKY;
    }

    @Override public void onDestroy() {
        if (running == this) running = null;
        main.removeCallbacksAndMessages(null);
        stopWatching();
        quiet();
        try { if (server != null) server.close(); } catch (IOException ignored) { }
        try { if (advert != null) getSystemService(NsdManager.class).unregisterService(advert); } catch (RuntimeException ignored) { }
        try { if (cellular != null) getSystemService(ConnectivityManager.class).unregisterNetworkCallback(cellular); } catch (RuntimeException ignored) { }
        try { BluetoothLeAdvertiser a = advertiser(); if (a != null && beacon != null) a.stopAdvertising(beacon); } catch (RuntimeException ignored) { }
        work.shutdownNow();
        super.onDestroy();
    }

    // Notification

    private Notification notification() {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        Notification.Builder b = new Notification.Builder(this, "link").setSmallIcon(R.drawable.ic_link).setOngoing(true)
                .setContentTitle("Location is shared with your iPhone").setContentText(status).setContentIntent(open)
                .addAction(action("Stop sharing", STOP));
        if (player != null) b.addAction(action("Stop ringing", QUIET));
        if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        return b.build();
    }

    private Notification.Action action(String title, String name) {
        PendingIntent p = PendingIntent.getService(this, name.hashCode(), new Intent(this, LinkService.class).setAction(name), PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Action.Builder(null, title, p).build();
    }

    private void say(String s) {
        main.post(() -> {
            status = s + " at " + DateFormat.getTimeInstance(DateFormat.SHORT).format(new Date());
            if (running == this) getSystemService(NotificationManager.class).notify(1, notification());
        });
    }

    // Wi-Fi

    private void serve() {
        try {
            SecretKeySpec key = Secure.key(code);
            server = new ServerSocket(0);
            NsdServiceInfo info = new NsdServiceInfo();
            info.setServiceName("CellScope " + Build.MODEL);
            info.setServiceType("_cellscope-link._tcp");
            info.setPort(server.getLocalPort());
            advert = new NsdManager.RegistrationListener() {
                @Override public void onRegistrationFailed(NsdServiceInfo i, int e) { say("Could not announce on Wi-Fi"); }
                @Override public void onUnregistrationFailed(NsdServiceInfo i, int e) { }
                @Override public void onServiceRegistered(NsdServiceInfo i) { }
                @Override public void onServiceUnregistered(NsdServiceInfo i) { }
            };
            getSystemService(NsdManager.class).registerService(info, NsdManager.PROTOCOL_DNS_SD, advert);
            while (!server.isClosed()) {
                Socket s = server.accept();
                try { work.execute(() -> answer(s, key)); } catch (RejectedExecutionException e) { s.close(); }
            }
        } catch (IOException | GeneralSecurityException | RuntimeException e) {
            if (running == this) say("Wi-Fi link stopped");
        }
    }

    private void answer(Socket socket, SecretKeySpec key) {
        try (Socket s = socket) {
            s.setSoTimeout(10_000);
            DataInputStream in = new DataInputStream(s.getInputStream());
            DataOutputStream out = new DataOutputStream(s.getOutputStream());
            byte[] hello = Secure.random(Secure.HELLO);
            out.write(hello);
            out.flush();
            byte[] ask = Secure.read(in);
            // Fails unless the sender has the pairing code and sealed this for this very connection.
            String command = Secure.open(key, ask, Secure.label("ask"), hello);
            String reply;
            switch (command) {
                case "report": main.post(this::watchPosition); reply = Report.build(this, code, "asked over Wi-Fi", false, 6000); say("Answered your iPhone over Wi-Fi"); break;
                case "ring": main.post(this::ring); reply = "ok"; break;
                case "quiet": main.post(this::quiet); reply = "ok"; break;
                default: reply = "unknown";
            }
            Secure.write(out, Secure.seal(key, reply, Secure.random(Secure.NONCE), Secure.label("answer"), hello, Secure.nonceOf(ask)));
        } catch (IOException | GeneralSecurityException ignored) {
            // A stranger or a dropped connection. It learns nothing.
        }
    }

    private void stopWatching() {
        if (isWatching) getSystemService(LocationManager.class).removeUpdates(watching);
        isWatching = false;
    }

    /** Keeps the position warm while the iPhone is watching, and stops a minute after it last asked. */
    private void watchPosition() {
        main.removeCallbacks(idle);
        main.postDelayed(idle, 60_000);
        if (isWatching || running != this) return;
        LocationManager m = getSystemService(LocationManager.class);
        try {
            for (String p : Report.providers(m)) m.requestLocationUpdates(p, 2000, 0, watching, Looper.getMainLooper());
            isWatching = true;
        } catch (RuntimeException ignored) { /* Location was switched off or refused. The report then says so by leaving it out. */ }
    }

    // Texts

    private void watchCellular() {
        cellular = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network n) {
                // Android reports a connection that already exists straight away. Only new ones count.
                if (SystemClock.elapsedRealtime() - started < 3000 || !Settings.texts(LinkService.this)) return;
                main.postDelayed(() -> text("cellular connected", false), 10_000);
            }
        };
        getSystemService(ConnectivityManager.class).registerNetworkCallback(new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR).addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), cellular);
    }

    /** Called for texts from the paired number that carry the pairing code. */
    void received(String body) {
        String[] words = body.toUpperCase(java.util.Locale.ROOT).split("[^A-Z0-9]+");
        boolean paired = false, locate = false, ring = false;
        for (String w : words) { paired |= w.equals(code); locate |= w.equals("LOCATE"); ring |= w.equals("RING"); }
        if (!paired) return;
        if (ring) ring();
        if (locate) text("asked by text", true);
    }

    /** Sends only to the number saved on this phone. Automatic texts are at least ten minutes apart. */
    void text(String why, boolean asked) {
        String number = Settings.number(this);
        long now = SystemClock.elapsedRealtime();
        if (number.isEmpty() || now - lastText < (asked ? 20_000 : TEXT_GAP)) return;
        if (checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) { say("Not allowed to send texts"); return; }
        lastText = now;
        try {
            work.execute(() -> {
                try {
                    SmsManager m = Build.VERSION.SDK_INT >= 31 ? getSystemService(SmsManager.class) : SmsManager.getDefault();
                    String s = Report.build(this, code, why, true, 25_000);
                    m.sendMultipartTextMessage(number, null, m.divideMessage(s), null, null);
                    say("Texted your iPhone");
                } catch (RuntimeException e) { say("Could not send the text"); }
            });
        } catch (RejectedExecutionException ignored) { }
    }

    // Finding

    private BluetoothLeAdvertiser advertiser() {
        BluetoothManager m = getSystemService(BluetoothManager.class);
        BluetoothAdapter a = m == null ? null : m.getAdapter();
        return a == null || !a.isEnabled() ? null : a.getBluetoothLeAdvertiser();
    }

    private void startBeacon() {
        try {
            BluetoothLeAdvertiser a = advertiser();
            if (a == null) return;
            beacon = new AdvertiseCallback() { };
            a.startAdvertising(new AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH).setConnectable(false).build(),
                    new AdvertiseData.Builder().addServiceUuid(BEACON).setIncludeTxPowerLevel(true).build(), beacon);
        } catch (RuntimeException ignored) { /* Bluetooth is off or not allowed. Everything else still works. */ }
    }

    private void ring() {
        if (player != null) return;
        try {
            AudioManager audio = getSystemService(AudioManager.class);
            MediaPlayer p = new MediaPlayer();
            p.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build());
            p.setDataSource(this, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM));
            p.setLooping(true);
            p.prepare();
            oldVolume = audio.getStreamVolume(AudioManager.STREAM_ALARM);
            audio.setStreamVolume(AudioManager.STREAM_ALARM, audio.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0);
            p.start();
            player = p;
            main.postDelayed(this::quiet, RING_TIME);
            say("Ringing for your iPhone");
        } catch (IOException | RuntimeException e) { say("Could not ring"); }
    }

    private void quiet() {
        if (player == null) return;
        player.release();
        player = null;
        try { getSystemService(AudioManager.class).setStreamVolume(AudioManager.STREAM_ALARM, oldVolume, 0); } catch (RuntimeException ignored) { }
        say("Stopped ringing");
    }
}
