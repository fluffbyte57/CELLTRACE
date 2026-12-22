package com.cellscope.link;

import android.content.Context;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;

final class Shell {
    private static final int LIMIT = 8 << 20;

    /** Runs as root, only when the owner switched that on. Returns null when it is off, refused or too slow. */
    static String root(Context c, long wait, String script) {
        // A refusal gives a non-zero exit, so the script itself always ends with zero.
        return Settings.root(c) ? run(wait, "su", "-c", script + "\nexit 0") : null;
    }

    /** Output is redacted here, so no caller can forget to. */
    static String run(long wait, String... command) {
        Process p;
        try {
            p = new ProcessBuilder(command).redirectErrorStream(true).start();
        } catch (IOException | SecurityException e) {
            Journal.add("Could not run " + command[0], e);
            return null;
        }
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        Thread reader = new Thread(() -> {
            byte[] b = new byte[16384];
            try (InputStream in = p.getInputStream()) {
                for (int n; (n = in.read(b)) > 0; ) synchronized (out) { if (out.size() < LIMIT) out.write(b, 0, n); }
            } catch (IOException ignored) { /* The process was stopped. */ }
        });
        reader.setDaemon(true);
        reader.start();
        try {
            p.getOutputStream().close();
        } catch (IOException ignored) { }
        try {
            if (!p.waitFor(wait, TimeUnit.MILLISECONDS)) { Journal.add(command[0] + " took too long"); return null; }
            reader.join(2000);
            if (p.exitValue() != 0) { Journal.add(command[0] + " ended with " + p.exitValue()); return null; }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return null;
        } finally { p.destroyForcibly(); }
        synchronized (out) { return Redact.clean(new String(out.toByteArray(), StandardCharsets.UTF_8)); }
    }

    private Shell() {}
}
