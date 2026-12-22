package com.cellscope.link;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.location.LocationListener;
import android.location.LocationManager;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.MediaPlayer;
import android.media.RingtoneManager;
import android.media.ToneGenerator;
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
    private static final long TEXT_GAP = 10 * 60_000, RING_TIME = 60_000;

    static LinkService running;

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService work = Executors.newFixedThreadPool(4);
    private ServerSocket server;
    private NsdManager.RegistrationListener advert;
    private ConnectivityManager.NetworkCallback cellular;
    private final LocationListener watching = l -> { };
    private final Runnable idle = this::stopWatching;
    private final Runnable silence = this::quiet;
    private boolean isWatching;
    private BluetoothLink bluetooth;
    private BroadcastReceiver bluetoothChanges;
    private MediaPlayer player;
    private ToneGenerator tone;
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
            Journal.add("Could not start", e);
            stopSelf();
            return START_NOT_STICKY;
        }
        if (code.isEmpty()) { stopSelf(); return START_NOT_STICKY; }
        running = this;
        started = SystemClock.elapsedRealtime();
        Settings.setActive(this, true);
        work.execute(this::serve);
        watchCellular();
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
        if (bluetoothChanges != null) unregisterReceiver(bluetoothChanges);
        if (bluetooth != null) bluetooth.stop();
        work.shutdownNow();
        super.onDestroy();
    }

    // Notification

    private Notification notification() {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        Notification.Builder b = new Notification.Builder(this, "link").setSmallIcon(R.drawable.ic_link).setOngoing(true)
                .setContentTitle("Location is shared with your iPhone").setContentText(status).setContentIntent(open)
                .addAction(action("Stop sharing", STOP));
        if (player != null || tone != null) b.addAction(action("Stop ringing", QUIET));
        if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        return b.build();
    }

    private Notification.Action action(String title, String name) {
        PendingIntent p = PendingIntent.getService(this, name.hashCode(), new Intent(this, LinkService.class).setAction(name), PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Action.Builder(null, title, p).build();
    }

    private void say(String s) {
        Journal.add(s);
        main.post(() -> {
            status = s + " at " + DateFormat.getTimeInstance(DateFormat.SHORT).format(new Date());
            if (running == this) getSystemService(NotificationManager.class).notify(1, notification());
        });
    }

    // Wi-Fi

    private void serve() {
        try {
            SecretKeySpec key = Secure.key(code);
            main.post(() -> startBluetooth(key));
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
            if (running == this) { Journal.add("Wi-Fi link", e); say("Wi-Fi link stopped"); }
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
                case "report": main.post(this::watchPosition); reply = Report.build(this, code, "asked over Wi-Fi", Report.Size.FULL, 6000); say("Answered your iPhone over Wi-Fi"); break;
                case "details": reply = Details.build(this); say("Sent details to your iPhone"); break;
                case "logs": reply = Details.logs(this); say("Sent logs to your iPhone"); break;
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
                    String s = Report.build(this, code, why, Report.Size.SHORT, 25_000);
                    m.sendMultipartTextMessage(number, null, m.divideMessage(s), null, null);
                    say("Texted your iPhone");
                } catch (RuntimeException e) { say("Could not send the text"); }
            });
        } catch (RejectedExecutionException ignored) { }
    }

    // Finding

    private void startBluetooth(SecretKeySpec key) {
        if (running != this) return;
        bluetooth = new BluetoothLink(this, key, work, () -> {
            String s = Report.build(this, code, "asked by Bluetooth", Report.Size.SHORT, 4000);
            say("Answered your iPhone by Bluetooth");
            return s;
        });
        bluetoothChanges = new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                int state = i.getIntExtra(BluetoothAdapter.EXTRA_STATE, 0);
                if (state == BluetoothAdapter.STATE_ON) bluetooth.start();
                if (state == BluetoothAdapter.STATE_TURNING_OFF) bluetooth.stop();
            }
        };
        registerReceiver(bluetoothChanges, new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED));
        bluetooth.start();
    }

    private void ring() {
        if (player != null || tone != null) return;
        AudioManager audio = getSystemService(AudioManager.class);
        try {
            oldVolume = audio.getStreamVolume(AudioManager.STREAM_ALARM);
            audio.setStreamVolume(AudioManager.STREAM_ALARM, audio.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0);
        } catch (RuntimeException e) { Journal.add("Volume unchanged", e); }
        MediaPlayer p = new MediaPlayer();
        try {
            p.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build());
            p.setDataSource(this, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM));
            p.setLooping(true);
            p.prepare();
            p.start();
            player = p;
        } catch (IOException | RuntimeException e) {
            p.release();
            // Before the first unlock the alarm sound may be out of reach, so a plain tone stands in.
            try {
                tone = new ToneGenerator(AudioManager.STREAM_ALARM, ToneGenerator.MAX_VOLUME);
                tone.startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK, (int) RING_TIME);
            } catch (RuntimeException f) { restoreVolume(); say("Could not ring"); return; }
        }
        main.postDelayed(silence, RING_TIME);
        say("Ringing for your iPhone");
    }

    private void quiet() {
        main.removeCallbacks(silence);
        if (player == null && tone == null) return;
        if (player != null) player.release();
        if (tone != null) tone.release();
        player = null;
        tone = null;
        restoreVolume();
        say("Stopped ringing");
    }

    private void restoreVolume() {
        try { if (oldVolume >= 0) getSystemService(AudioManager.class).setStreamVolume(AudioManager.STREAM_ALARM, oldVolume, 0); } catch (RuntimeException ignored) { }
        oldVolume = -1;
    }
}
