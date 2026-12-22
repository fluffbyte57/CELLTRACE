package com.cellscope.link;

import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.Date;
import java.util.Locale;

/** This app's own log, kept in memory only. */
final class Journal {
    private static final ArrayDeque<String> LINES = new ArrayDeque<>();

    static synchronized void add(String s) {
        if (LINES.size() >= 500) LINES.removeFirst();
        LINES.add(new SimpleDateFormat("yyyy-MM-dd HH:mm:ss ", Locale.ROOT).format(new Date()) + s);
    }

    static void add(String s, Throwable e) { add(s + ": " + e.getClass().getSimpleName() + " " + e.getMessage()); }
    static synchronized String text() { return String.join("\n", LINES); }
    private Journal() {}
}
