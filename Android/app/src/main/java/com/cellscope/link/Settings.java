package com.cellscope.link;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.UserManager;

final class Settings {
    private static boolean moved;

    /** Kept where Android can read it before the first unlock, because sharing starts as soon as the phone is on. */
    private static synchronized SharedPreferences of(Context c) {
        Context early = c.createDeviceProtectedStorageContext();
        // Version 1.0 kept them in the storage that stays locked until the first unlock.
        if (!moved && c.getSystemService(UserManager.class).isUserUnlocked()) moved = early.moveSharedPreferencesFrom(c, "link");
        return early.getSharedPreferences("link", Context.MODE_PRIVATE);
    }

    static String code(Context c) { return of(c).getString("code", ""); }
    static String number(Context c) { return of(c).getString("number", ""); }
    static boolean texts(Context c) { return of(c).getBoolean("texts", true); }
    static boolean active(Context c) { return of(c).getBoolean("active", false); }
    static void save(Context c, String code, String number, boolean texts) {
        of(c).edit().putString("code", Secure.normal(code)).putString("number", number.trim()).putBoolean("texts", texts).apply();
    }
    static boolean root(Context c) { return of(c).getBoolean("root", false); }
    static void setRoot(Context c, boolean on) { of(c).edit().putBoolean("root", on).apply(); }
    static void setActive(Context c, boolean on) { of(c).edit().putBoolean("active", on).apply(); }
    private Settings() {}
}
