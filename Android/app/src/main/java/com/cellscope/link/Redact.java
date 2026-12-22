package com.cellscope.link;

import java.util.regex.Pattern;

/**
 * Every log and every root output passes through here before it leaves the phone. It removes modem and SIM identifiers,
 * phone numbers, email addresses and credentials. It would rather remove too much than too little.
 */
final class Redact {
    static final String LINE = "[line removed: modem or SIM identifier]", NUMBER = "[number removed]";

    // Case matters: "timeInMillis" contains "imeI" and "frameId" contains "meId", and neither is an identifier.
    private static final Pattern IDENTIFIER = Pattern.compile("(?<!t)imei|Imei|(?<!T)IMEI|imsi|Imsi|IMSI|[iI]cc[iI]d|ICCID"
            + "|(?<![a-z])meid|Meid|(?<![A-Z])MEID|msisdn|Msisdn|MSISDN|[sS]ubscriber_?[iI]d|[lL]ine1_?[nN]umber");
    private static final Pattern LINKED = Pattern.compile("(?i)\\b(tel|sms|smsto|mmsto):[+\\d%][\\d%a-f().\\- ]{4,}");
    private static final Pattern PHONE = Pattern.compile("\\+\\d{10,15}(?!\\d)|\\+[1-9][\\d ().\\-]{8,18}\\d");
    private static final Pattern GROUPED = Pattern.compile("(?<!\\d)\\d{2}[- ]\\d{6}[- ]\\d{6}[- ]\\d{1,2}(?!\\d)");
    private static final Pattern LONG = Pattern.compile("\\d{14,}");
    private static final Pattern EMAIL = Pattern.compile("[\\w.%+\\-]+@[\\w\\-]+(\\.[\\w\\-]+)*\\.[A-Za-z]{2,}");
    private static final Pattern SECRET = Pattern.compile("(?i)(bearer\\s+|(?:password|passwd|passphrase|psk|presharedkey|secret|token|cookie)[\"']?\\s*[=:]\\s*)\\S+");

    static String clean(String text) {
        StringBuilder out = new StringBuilder(text.length());
        String[] lines = text.split("\n", -1);
        for (int i = 0; i < lines.length; i++) {
            if (i > 0) out.append('\n');
            out.append(line(lines[i]));
        }
        return out.toString();
    }

    private static String line(String s) {
        if (IDENTIFIER.matcher(s).find()) return LINE;
        s = LINKED.matcher(s).replaceAll("$1:" + NUMBER);
        s = PHONE.matcher(s).replaceAll(NUMBER);
        s = GROUPED.matcher(s).replaceAll(NUMBER);
        s = LONG.matcher(s).replaceAll(NUMBER);
        s = EMAIL.matcher(s).replaceAll("[email removed]");
        return SECRET.matcher(s).replaceAll("$1[removed]");
    }

    private Redact() {}
}
