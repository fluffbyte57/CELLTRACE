package com.cellscope.link;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.provider.Telephony;
import android.telephony.PhoneNumberUtils;
import android.telephony.SmsMessage;

/** Acts only while sharing is on, and only on texts from the paired number. Nothing is stored. */
public class SmsReceiver extends BroadcastReceiver {
    @SuppressWarnings("deprecation")
    @Override public void onReceive(Context c, Intent i) {
        LinkService s = LinkService.running;
        String number = Settings.number(c);
        if (s == null || number.isEmpty() || !Telephony.Sms.Intents.SMS_RECEIVED_ACTION.equals(i.getAction())) return;
        SmsMessage[] parts = Telephony.Sms.Intents.getMessagesFromIntent(i);
        if (parts == null || parts.length == 0 || !PhoneNumberUtils.compare(number, parts[0].getOriginatingAddress())) return;
        StringBuilder body = new StringBuilder();
        for (SmsMessage p : parts) if (p != null && p.getMessageBody() != null) body.append(p.getMessageBody());
        s.received(body.toString());
    }
}
