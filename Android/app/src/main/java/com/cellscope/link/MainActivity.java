package com.cellscope.link;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.text.InputType;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

public class MainActivity extends Activity {
    private final Handler main = new Handler(Looper.getMainLooper());
    private LinearLayout page;
    private EditText code, number;
    private Switch texts;
    private Button toggle, always, battery;
    private TextView state, preview;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        int pad = Math.round(20 * getResources().getDisplayMetrics().density);
        page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(pad, pad, pad, pad);
        ScrollView scroll = new ScrollView(this);
        scroll.setFitsSystemWindows(true);
        scroll.addView(page);
        setContentView(scroll);

        text("CellScope Link", 26);
        state = text("", 16);
        code = field("Pairing code, from CellScope on your iPhone", Settings.code(this), InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS);
        number = field("Your iPhone's number (optional, for texts)", Settings.number(this), InputType.TYPE_CLASS_PHONE);
        texts = new Switch(this);
        texts.setText("Text my iPhone when cellular connects");
        texts.setChecked(Settings.texts(this));
        page.addView(texts);
        Switch root = new Switch(this);
        root.setText("Use root for logs and more details");
        root.setChecked(Settings.root(this));
        root.setOnCheckedChangeListener((v, on) -> {
            Settings.setRoot(this, on);
            // Asking now lets the owner grant it while looking at the screen.
            if (on) new Thread(() -> {
                boolean works = Shell.root(this, 30_000, "id") != null;
                main.post(() -> toast(works ? "Root works" : "Root was refused or is not available"));
            }).start();
        });
        page.addView(root);
        toggle = button("", v -> toggle());
        always = button("Start sharing when the phone turns on", v -> requestPermissions(new String[]{Manifest.permission.ACCESS_BACKGROUND_LOCATION}, 2));
        battery = button("Keep sharing while the screen is off", v -> startActivity(
                new Intent(android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:" + getPackageName()))));
        button("Show what is shared", v -> show());
        preview = text("", 13);
        text("While sharing is on, a notification stays visible. Your paired iPhone can then read this phone's location, cells, battery and Wi-Fi, "
                + "make it ring, and find it by Bluetooth. A short report also goes to it by Bluetooth when it is near, for example after this phone turns on.\n\n"
                + "On the same Wi-Fi it can also ask for details, such as the model, build, network addresses, Android ID and Wi-Fi networks nearby, and for logs. "
                + "Without root the logs cover this app only. With root they cover the whole system and can show what other apps were doing, "
                + "and the details add the serial number, hardware addresses and the apps you installed.\n\n"
                + "It never reads the IMEI, SIM details, phone number, accounts or passwords, and it removes anything that looks like them from logs. "
                + "That filter cannot catch everything, so treat logs as private.\n\n"
                + "It reads incoming texts only to look for requests from your iPhone's number with the pairing code. "
                + "Nothing goes to a server. Texts go through your carrier. Use it only on a phone you own.", 13);
    }

    @Override protected void onResume() { super.onResume(); refresh(); }

    private void refresh() {
        boolean on = LinkService.running != null;
        state.setText(on ? "Sharing is on" : "Sharing is off");
        toggle.setText(on ? "Stop sharing" : "Start sharing");
        code.setEnabled(!on);
        number.setEnabled(!on);
        texts.setEnabled(!on);
        always.setVisibility(on && !has(Manifest.permission.ACCESS_BACKGROUND_LOCATION) ? View.VISIBLE : View.GONE);
        battery.setVisibility(on && !getSystemService(PowerManager.class).isIgnoringBatteryOptimizations(getPackageName()) ? View.VISIBLE : View.GONE);
    }

    private boolean has(String p) { return checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED; }

    private void toggle() {
        if (LinkService.running != null) {
            startService(new Intent(this, LinkService.class).setAction(LinkService.STOP));
            main.postDelayed(this::refresh, 500);
            return;
        }
        Settings.save(this, code.getText().toString(), number.getText().toString(), texts.isChecked());
        if (Settings.code(this).length() < 12) { toast("Enter the 12-character code from CellScope > Research > Test phone"); return; }
        List<String> need = new ArrayList<>(List.of(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.READ_PHONE_STATE));
        if (Build.VERSION.SDK_INT >= 31) { need.add(Manifest.permission.BLUETOOTH_ADVERTISE); need.add(Manifest.permission.BLUETOOTH_CONNECT); }
        if (Build.VERSION.SDK_INT >= 33) need.add(Manifest.permission.POST_NOTIFICATIONS);
        if (!Settings.number(this).isEmpty()) { need.add(Manifest.permission.SEND_SMS); need.add(Manifest.permission.RECEIVE_SMS); }
        need.removeIf(this::has);
        if (need.isEmpty()) start(); else requestPermissions(need.toArray(new String[0]), 1);
    }

    @Override public void onRequestPermissionsResult(int request, String[] names, int[] results) {
        if (request == 1) start(); else refresh();
    }

    private void start() {
        if (!has(Manifest.permission.ACCESS_FINE_LOCATION)) { toast("Precise location is needed. Cell details depend on it too."); return; }
        // Without this Android would hide the notification, and sharing must always be visible.
        if (Build.VERSION.SDK_INT >= 33 && !has(Manifest.permission.POST_NOTIFICATIONS)) { toast("Notifications must be allowed, so it is always clear when sharing is on."); return; }
        startForegroundService(new Intent(this, LinkService.class));
        main.postDelayed(this::refresh, 800);
    }

    private void show() {
        preview.setText("Reading…");
        String c = Settings.code(this);
        new Thread(() -> {
            String s = Report.build(this, c.isEmpty() ? "(no code)" : c, "preview", Report.Size.FULL, 8000);
            main.post(() -> preview.setText(s));
        }).start();
    }

    private void toast(String s) { Toast.makeText(this, s, Toast.LENGTH_LONG).show(); }

    private TextView text(String s, int size) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(size);
        t.setPadding(0, 16, 0, 16);
        t.setTextIsSelectable(true);
        page.addView(t);
        return t;
    }

    private EditText field(String label, String value, int type) {
        text(label, 14).setPadding(0, 24, 0, 0);
        EditText e = new EditText(this);
        e.setInputType(type);
        e.setSingleLine(true);
        e.setText(value);
        e.setContentDescription(label);
        page.addView(e);
        return e;
    }

    private Button button(String s, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setOnClickListener(l);
        page.addView(b);
        return b;
    }
}
