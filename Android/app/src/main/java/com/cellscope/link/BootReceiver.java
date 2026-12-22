package com.cellscope.link;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;

/**
 * Resumes sharing when the phone is switched on, if it was on before. The first signal comes before the first unlock.
 * It needs location set to "Allow all the time".
 */
public class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        boolean on = Intent.ACTION_LOCKED_BOOT_COMPLETED.equals(i.getAction()) || Intent.ACTION_BOOT_COMPLETED.equals(i.getAction());
        if (!on || LinkService.running != null) return;
        if (Settings.active(c)
                && c.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED)
            c.startForegroundService(new Intent(c, LinkService.class));
    }
}
