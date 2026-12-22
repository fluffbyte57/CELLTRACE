package com.cellscope.link;

import android.content.Context;
import android.content.SharedPreferences;

final class Settings {
    private static SharedPreferences of(Context c) { return c.getSharedPreferences("link", Context.MODE_PRIVATE); }
    static String code(Context c) { return of(c).getString("code", ""); }
    static String number(Context c) { return of(c).getString("number", ""); }
    static boolean texts(Context c) { return of(c).getBoolean("texts", true); }
    static boolean active(Context c) { return of(c).getBoolean("active", false); }
    static void save(Context c, String code, String number, boolean texts) {
        of(c).edit().putString("code", Secure.normal(code)).putString("number", number.trim()).putBoolean("texts", texts).apply();
    }
    static void setActive(Context c, boolean on) { of(c).edit().putBoolean("active", on).apply(); }
    private Settings() {}
}
