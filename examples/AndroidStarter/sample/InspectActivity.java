package dev.fujikit.inspector;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.res.ColorStateList;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbManager;
import android.os.Bundle;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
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
    private static final int PAPER = 0xfff6f3ed, INK = 0xff201e1b, MUTED = 0xff59554e;
    private static final int MARK = 0xffa5341e, RULE = 0xffd2ccc1;
    private TextView output;
    private LinearLayout setup;
    private LinearLayout settings;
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
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(PAPER);
        scroll.setFillViewport(true);
        LinearLayout body = column();
        scroll.addView(body);
        setContentView(scroll);
        fitSystemBars(scroll);

        text(body, "FujiKit    /    USB inspector", 16, INK, 0).setTypeface(Typeface.DEFAULT_BOLD);
        rule(body, 15);
        text(body, "DEVELOPER PREVIEW", 12, MARK, 24).setLetterSpacing(0.11f);
        heading(body, "Base settings", 34, 4);
        text(body, "X-T50   ·   Firmware 1.32", 17, INK, 2);
        text(body, "Check 14 manual settings against your camera menu. "
                + "This read skips custom slots and leaves the camera unchanged.", 16, MUTED, 14);
        setup = column();
        add(body, setup, 22);
        text(setup, "Before connecting", 16, INK, 0).setTypeface(Typeface.DEFAULT_BOLD);
        text(setup, "Close other camera apps. Set the camera to USB RAW CONV./BACKUP RESTORE, "
                + "then connect just one Fujifilm device.", 16, MUTED, 4);

        button = new Button(this);
        button.setText("Read base settings");
        button.setAllCaps(false);
        button.setTextSize(17);
        button.setMinHeight(dp(58));
        button.setTextColor(PAPER);
        button.setBackgroundTintList(new ColorStateList(
                new int[][] { {-android.R.attr.state_enabled}, {} }, new int[] {MUTED, MARK}));
        button.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { choose(); }
        });
        add(body, button, 16);
        output = text(body, "Results stay in memory. Nothing is saved or uploaded.", 15, MUTED, 8);
        output.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        settings = column();
        add(body, settings, 0);
    }

    // Android 15+ draws behind system bars. Use the same inset math on 13–14.
    @SuppressWarnings("deprecation")
    private void fitSystemBars(ScrollView scroll) {
        if (android.os.Build.VERSION.SDK_INT < 35) {
            getWindow().setDecorFitsSystemWindows(false);
            getWindow().setStatusBarColor(0);
            getWindow().setNavigationBarColor(0);
        }
        WindowInsetsController bars = getWindow().getInsetsController();
        int light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
        if (bars != null) bars.setSystemBarsAppearance(light, light);
        scroll.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
            @Override public WindowInsets onApplyWindowInsets(View view, WindowInsets insets) {
                Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                int width = dp(getResources().getConfiguration().screenWidthDp);
                int gutter = Math.max(dp(22), (width - safe.left - safe.right - dp(580)) / 2);
                view.setPadding(safe.left + gutter, safe.top + dp(20),
                        safe.right + gutter, safe.bottom + dp(28));
                return insets;
            }
        });
        scroll.requestApplyInsets();
    }

    private int dp(int n) {
        return Math.round(n * getResources().getDisplayMetrics().density);
    }

    private LinearLayout column() {
        LinearLayout group = new LinearLayout(this);
        group.setOrientation(LinearLayout.VERTICAL);
        return group;
    }

    private void add(LinearLayout parent, View view, int gap) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        params.topMargin = dp(gap);
        parent.addView(view, params);
    }

    private void rule(LinearLayout parent, int gap) {
        View line = new View(this);
        line.setBackgroundColor(RULE);
        line.setMinimumHeight(dp(1));
        add(parent, line, gap);
    }

    private TextView text(LinearLayout parent, String value, int sp, int color, int gap) {
        TextView label = new TextView(this);
        label.setText(value);
        label.setTextSize(sp);
        label.setLineSpacing(0, 1.08f);
        label.setTextColor(color);
        add(parent, label, gap);
        return label;
    }

    private void heading(LinearLayout parent, String value, int sp, int gap) {
        TextView label = text(parent, value, sp, INK, gap);
        label.setTypeface(Typeface.SERIF);
        label.setAccessibilityHeading(true);
    }

    private void progress(String message) {
        output.setTextColor(MUTED);
        output.setText(message);
    }

    private void choose() {
        button.setEnabled(false);
        button.setText("Read base settings");
        settings.removeAllViews();
        progress("Looking for a USB camera…");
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
            progress("Waiting for USB permission…");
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
        progress("Reading base settings…");
        worker.execute(new Runnable() {
            @Override public void run() {
                BaseRecipe result = null;
                String failure = null;
                try {
                    RecipeReader.Snapshot sample = AndroidRecipeReader.read(usb, selected, 5000);
                    if (sample.unavailable.isEmpty()) {
                        result = BaseRecipe.decode(sample.model, sample.firmware, sample.words);
                    } else {
                        StringBuilder missing = new StringBuilder("Incomplete read. Missing properties");
                        for (int id : sample.unavailable.keySet()) {
                            missing.append(String.format(Locale.ROOT, " 0x%04X", id));
                        }
                        failure = missing.toString();
                    }
                } catch (IOException e) {
                    failure = e.getMessage();
                } catch (IllegalArgumentException | SecurityException e) {
                    failure = "Unsupported data or lost USB permission.";
                }
                final BaseRecipe recipe = result;
                final String message = failure;
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        if (isDestroyed() || isFinishing()) return;
                        if (recipe != null) display(recipe);
                        else show(message == null ? "Unable to read base settings." : message);
                    }
                });
            }
        });
    }

    private void display(BaseRecipe recipe) {
        setup.setVisibility(View.GONE);
        button.setText("Read again");
        progress("Read complete. Compare starred values with the camera menu. "
                + "Each property ID is followed by its raw value.");
        heading(settings, "Manual settings", 25, 20);
        for (BaseRecipe.Field f : recipe.fields()) {
            rule(settings, 14);
            LinearLayout row = column();
            row.setScreenReaderFocusable(true);
            add(settings, row, 12);
            String name = f.key.replaceAll("([A-Z])", " $1").toLowerCase(Locale.ROOT)
                    .replace("wb shift", "WB shift").replace("high iso nr", "high ISO NR")
                    .replace("color chrome fx blue", "Color Chrome FX Blue");
            name = Character.toUpperCase(name.charAt(0)) + name.substring(1);
            text(row, name, 14, MUTED, 0);
            boolean needsCheck = f.evidence != BaseRecipe.Evidence.MENU_MATCHED;
            String value = f.value == null ? "Unknown" : f.value;
            text(row, needsCheck ? value + " *" : value, 20, INK, 1).setTypeface(Typeface.DEFAULT_BOLD);
            text(row, String.format(Locale.ROOT, "0x%04X   →   0x%04X", f.property, f.word), 13, MUTED, 2)
                    .setTypeface(Typeface.MONOSPACE);
            String note = needsCheck ? "Check against menu" : "";
            if (f.mayBeInactive) note += (note.isEmpty() ? "" : "  ·  ") + "May be inactive";
            if (f.profileValue == null) note += (note.isEmpty() ? "" : "  ·  ") + "Review only";
            if (!note.isEmpty()) text(row, note, 14, MARK, 3);
        }
        button.setEnabled(true);
    }

    private void show(String message) {
        setup.setVisibility(View.VISIBLE);
        output.setTextColor(MARK);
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
