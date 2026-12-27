package android.hardware.usb;

import android.os.Looper;
import dev.fujikit.usb.AndroidRecipeReader;
import java.io.IOException;

/** Exercise the actual SDK-compiled adapter on the JVM against only the methods it calls. */
public final class PlatformTest {
    private enum Scenario {
        MAIN_THREAD, WRONG_VENDOR, DENIED, MISSING_OUTPUT, DUPLICATE_OUTPUT, WRONG_ALTERNATE,
        WRONG_CLASS, BAD_PACKET_SIZE, UNAVAILABLE, FAILED_CLAIM, REVOKED, FAILED_RELEASE, SUCCESS
    }

    private static void check(boolean ok, Scenario scenario) {
        if (!ok) throw new AssertionError(scenario);
    }

    public static void main(String[] args) {
        for (Scenario scenario : Scenario.values()) {
            UsbDevice device = new UsbDevice();
            UsbManager manager = new UsbManager();
            UsbDeviceConnection connection = manager.connection;
            Looper.foreground = scenario == Scenario.MAIN_THREAD;
            switch (scenario) {
                case WRONG_VENDOR: device.vendor = 0; break;
                case DENIED: manager.granted = false; break;
                case MISSING_OUTPUT: device.ptp.endpointCount = 1; break;
                case DUPLICATE_OUTPUT: device.ptp.endpointCount = 3; break;
                case WRONG_ALTERNATE: device.ptp.alternateSetting = 1; break;
                case WRONG_CLASS: device.ptp.deviceClass = 255; break;
                case BAD_PACKET_SIZE: device.ptp.packetSize = 0; break;
                case UNAVAILABLE: manager.available = false; break;
                case FAILED_CLAIM: connection.allowClaim = false; break;
                case REVOKED: connection.revoked = true; break;
                case FAILED_RELEASE: connection.allowRelease = false; break;
                default: break;
            }
            try {
                int value = AndroidRecipeReader.read(manager, device, 5000).words.get(0xD001);
                check(scenario == Scenario.SUCCESS && value == 2 && connection.requests == 5, scenario);
            } catch (IllegalStateException error) {
                check(scenario == Scenario.MAIN_THREAD, scenario);
            } catch (IOException error) {
                check(scenario != Scenario.SUCCESS && !error.toString().contains("PRIVATE"), scenario);
            }
            boolean claimed = scenario == Scenario.REVOKED || scenario == Scenario.FAILED_RELEASE ||
                    scenario == Scenario.SUCCESS;
            boolean opened = claimed || scenario == Scenario.FAILED_CLAIM;
            check(manager.opens == (opened || scenario == Scenario.UNAVAILABLE ? 1 : 0), scenario);
            check(connection.claims == (opened ? 1 : 0), scenario);
            check(connection.closes == (opened ? 1 : 0), scenario);
            check(connection.releases == (claimed ? 1 : 0), scenario);
        }
        System.out.println("USB adapter passed " + Scenario.values().length + " simulated platform cases.");
    }
}
