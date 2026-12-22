package com.cellscope.link;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Locale;
import javax.crypto.Cipher;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * Encryption shared with the iPhone app (LinkCrypto.swift). Both sides derive one AES-256 key from the pairing code.
 * A message is a 12-byte nonce, the ciphertext and a 16-byte tag. Each is tied to its own connection, so a
 * recorded message cannot be played back later.
 */
final class Secure {
    static final int HELLO = 16, NONCE = 12, LIMIT = 65536;
    private static final SecureRandom RANDOM = new SecureRandom();

    static byte[] random(int n) { byte[] b = new byte[n]; RANDOM.nextBytes(b); return b; }

    static SecretKeySpec key(String code) throws GeneralSecurityException {
        PBEKeySpec spec = new PBEKeySpec(normal(code).toCharArray(), "CellScope link v1".getBytes(StandardCharsets.UTF_8), 200_000, 256);
        return new SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded(), "AES");
    }

    static String normal(String code) { return code.toUpperCase(Locale.ROOT).replaceAll("[^A-Z0-9]", ""); }

    static byte[] seal(SecretKeySpec key, String text, byte[] nonce, byte[]... context) throws GeneralSecurityException {
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE, key, new GCMParameterSpec(128, nonce));
        for (byte[] b : context) c.updateAAD(b);
        return join(nonce, c.doFinal(text.getBytes(StandardCharsets.UTF_8)));
    }

    static String open(SecretKeySpec key, byte[] box, byte[]... context) throws GeneralSecurityException {
        if (box.length < NONCE + 16) throw new GeneralSecurityException("short");
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, box, 0, NONCE));
        for (byte[] b : context) c.updateAAD(b);
        return new String(c.doFinal(box, NONCE, box.length - NONCE), StandardCharsets.UTF_8);
    }

    static byte[] label(String s) { return s.getBytes(StandardCharsets.UTF_8); }
    static byte[] nonceOf(byte[] box) { return Arrays.copyOf(box, NONCE); }

    static void write(DataOutputStream out, byte[] box) throws IOException { out.writeInt(box.length); out.write(box); out.flush(); }

    static byte[] read(DataInputStream in) throws IOException {
        int n = in.readInt();
        if (n < 0 || n > LIMIT) throw new IOException("size");
        byte[] b = new byte[n];
        in.readFully(b);
        return b;
    }

    private static byte[] join(byte[] a, byte[] b) {
        byte[] r = Arrays.copyOf(a, a.length + b.length);
        System.arraycopy(b, 0, r, a.length, b.length);
        return r;
    }

    private Secure() {}
}
