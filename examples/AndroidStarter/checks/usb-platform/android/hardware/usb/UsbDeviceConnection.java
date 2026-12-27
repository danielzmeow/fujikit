package android.hardware.usb;

import dev.fujikit.usb.SimulatedCamera;
import java.io.IOException;
import java.util.Collections;

public final class UsbDeviceConnection {
    private final SimulatedCamera target = new SimulatedCamera(Collections.singletonMap(0xD001, 2));
    int claims, releases, closes, requests;
    boolean allowClaim = true, allowRelease = true, revoked;

    public boolean claimInterface(UsbInterface ptp, boolean force) {
        if (force || closes != 0) throw new AssertionError("Forced claim or use after close.");
        claims++;
        return allowClaim;
    }

    public boolean releaseInterface(UsbInterface ptp) {
        if (claims != 1 || !allowClaim || closes != 0) throw new AssertionError("No live claim.");
        releases++;
        return allowRelease;
    }

    public int bulkTransfer(UsbEndpoint endpoint, byte[] data, int length, int timeout) throws IOException {
        if (length != data.length || timeout <= 0 || claims != 1 || !allowClaim || releases != 0 || closes != 0) {
            throw new AssertionError("Invalid USB transfer.");
        }
        if (revoked) throw new SecurityException("PRIVATE");
        if (endpoint.getDirection() == 128) return target.receive(data, timeout);
        requests++;
        return target.send(data, timeout);
    }

    public void close() { closes++; }
}
