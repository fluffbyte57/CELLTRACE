package com.cellscope.link;

/** Plain Java, no Android: javac -d out app/src/main/java/com/cellscope/link/Redact.java test/RedactCheck.java && java -cp out com.cellscope.link.RedactCheck */
class RedactCheck {
    static void gone(String line, String secret) {
        String s = Redact.clean(line);
        if (s.contains(secret)) throw new AssertionError("leaked: " + s);
    }

    static void kept(String line) {
        String s = Redact.clean(line);
        if (!s.equals(line)) throw new AssertionError("changed: " + line + " -> " + s);
    }

    public static void main(String[] a) {
        gone("I Radio: device 490154203237518 ready", "490154203237518");
        gone("x4901542032375187y", "4901542032375187");
        gone("id 49-015420-323751-8", "015420");
        gone("card 89014103211118510720F", "8901410321111851");
        gone("dialling +15555550123 now", "5555550123");
        gone("dialling +1 (555) 555-0123 now", "555-0123");
        gone("intent dat=tel:555-555-0123", "555-0123");
        gone("intent dat=tel:%2B15555550123", "5555550123");
        gone("[ril.imei]: [ABC]", "ABC");
        gone("mImei=ABC", "ABC");
        gone("getMeid ABC", "ABC");
        gone("gsm.sim.iccId: ABC", "ABC");
        gone("mIccId=ABC", "ABC");
        gone("IMSI ABC", "ABC");
        gone("account someone@example.com signed in", "someone");
        gone("Authorization: Bearer abc.def", "abc.def");
        gone("psk=\"hunter22\"", "hunter22");
        gone("ok\n490154203237518\nok", "490154203237518");
        kept("12-22 02:51:53.508   855   855 I Tag: timeInMillis=1797908306 frameId=3");
        kept("boot: 1797908306\nboots: 12\nmac: aa:bb:cc:dd:ee:ff");
        kept("android.hardware.bluetooth@1.1::IBluetoothHci");
        kept("samsung/q6qsqw/q6q:16/BP2A.250605.031/F956USQU2:user/release-keys");
        System.out.println("redaction check passed");
    }
}
