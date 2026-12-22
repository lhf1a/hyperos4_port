package com.meizu.m2392.aodguard;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

public final class AlarmReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        AodScheduleGuard.onEvent(context, false);
    }
}
