package dev.fujikit.inspector;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbManager;
import android.os.Bundle;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import dev.fujikit.recipe.BaseRecipe;
import dev.fujikit.usb.AndroidRecipeReader;
import dev.fujikit.usb.RecipeReader;
import java.io.IOException;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** API 33+ example. One explicit read. Never save, share, or start on USB attachment. */
public final class InspectActivity extends Activity {
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final String action = "dev.fujikit.inspector.PERMISSION." + UUID.randomUUID();
    private UsbManager usb;
    private UsbDevice pending;
    private PendingIntent callback;
    private TextView output;
    private Button button;
    private final BroadcastReceiver permissionResult = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (pending == null || !action.equals(intent.getAction())) return;
            UsbDevice chosen = pending;
            pending = null;
            callback = null;
            // Ignore all incoming extras. Check the grant on the selected device itself.
            startScan(chosen);
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        usb = getSystemService(UsbManager.class);
        registerReceiver(permissionResult, new IntentFilter(action), Context.RECEIVER_NOT_EXPORTED);
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(getResources().getDisplayMetrics().density * 20);
        body.setPadding(pad, pad, pad, pad);
        TextView intro = new TextView(this);
        intro.setTextSize(19);
        intro.setText("X-T50 · firmware 1.32\n\nUse USB RAW CONV./BACKUP RESTORE. "
                + "Connect only one Fujifilm device. Close other camera apps.\n\n"
                + "Experimental read of base settings. No slot selection or camera changes.\n");
        body.addView(intro);
        button = new Button(this);
        button.setText("Read base settings");
        button.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { choose(); }
        });
        body.addView(button);
        output = new TextView(this);
        output.setTextSize(16);
        body.addView(output);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(body);
        setContentView(scroll);
    }

    private void choose() {
        button.setEnabled(false);
        output.setText("");
        UsbDevice selected = null;
        if (usb == null) { show("USB host unavailable."); return; }
        for (UsbDevice d : usb.getDeviceList().values()) {
            if (d.getVendorId() != 0x04cb) continue;
            if (selected != null) { show("Disconnect other Fujifilm devices first."); return; }
            selected = d;
        }
        if (selected == null) { show("No Fujifilm USB device found."); return; }
        try {
            if (usb.hasPermission(selected)) { startScan(selected); return; }
            pending = selected;
            callback = PendingIntent.getBroadcast(this, 0, new Intent(action).setPackage(getPackageName()),
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_ONE_SHOT);
            usb.requestPermission(selected, callback);
        } catch (SecurityException | IllegalArgumentException e) {
            cancelRequest();
            show("USB permission unavailable. Check the connection.");
        }
    }

    private void startScan(final UsbDevice selected) {
        UsbDevice attached = usb.getDeviceList().get(selected.getDeviceName());
        if (attached == null || selected.getDeviceId() != attached.getDeviceId()
                || attached.getVendorId() != 0x04cb || selected.getProductId() != attached.getProductId()
                || !usb.hasPermission(attached)) {
            show("Permission denied or camera disconnected.");
            return;
        }
        output.setText("Reading base settings…");
        worker.execute(new Runnable() {
            @Override public void run() {
                String result;
                try {
                    result = describe(AndroidRecipeReader.read(usb, selected, 5000));
                } catch (IOException e) {
                    result = e.getMessage();
                } catch (IllegalArgumentException | SecurityException e) {
                    result = "Unsupported data or lost USB permission.";
                }
                final String message = result;
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        if (!isDestroyed() && !isFinishing()) show(message);
                    }
                });
            }
        });
    }

    private static String describe(RecipeReader.Snapshot sample) {
        StringBuilder text = new StringBuilder("Base / manual settings\n");
        if (!sample.unavailable.isEmpty()) {
            text.append("Incomplete read. Missing properties\n");
            for (int id : sample.unavailable.keySet()) text.append(String.format(Locale.ROOT, "0x%04X ", id));
            return text.toString();
        }
        BaseRecipe recipe = BaseRecipe.decode(sample.model, sample.firmware, sample.words);
        text.append("Compare against the menu. * marks values still needing confirmation.\n");
        for (BaseRecipe.Field f : recipe.fields()) {
            text.append("\n").append(f.key).append("   ").append(f.value == null ? "Unknown" : f.value);
            if (f.evidence != BaseRecipe.Evidence.MENU_MATCHED) text.append(" *");
            text.append(String.format(Locale.ROOT, "  (0x%04X)", f.word));
            if (f.mayBeInactive) text.append(" · may be inactive");
            if (f.profileValue == null) text.append(" · review only");
            text.append("\n");
        }
        return text.toString();
    }

    private void show(String message) {
        output.setText(message);
        button.setEnabled(true);
    }

    private void cancelRequest() {
        pending = null;
        if (callback != null) callback.cancel();
        callback = null;
    }

    @Override protected void onDestroy() {
        unregisterReceiver(permissionResult);
        cancelRequest();
        worker.shutdownNow();
        super.onDestroy();
    }
}
