package dev.fujikit.usb;

import android.hardware.usb.UsbConstants;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbDeviceConnection;
import android.hardware.usb.UsbEndpoint;
import android.hardware.usb.UsbInterface;
import android.hardware.usb.UsbManager;
import android.os.Looper;
import java.io.IOException;

/**
 * Blocking one-shot scan of a caller-selected and authorized camera on Android API 21+.
 * This class never enumerates devices, asks for permission or detaches another driver.
 */
public final class AndroidRecipeReader {
    private AndroidRecipeReader() {}

    public static RecipeReader.Snapshot read(UsbManager manager, UsbDevice device, int timeoutMillis)
            throws IOException {
        if (manager == null || device == null || timeoutMillis <= 0) {
            throw new IllegalArgumentException("Select a USB device and a positive timeout.");
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            throw new IllegalStateException("Run USB reads on a worker thread.");
        }
        try {
            if (device.getVendorId() != 0x04CB) throw new IOException("Expected a Fujifilm USB vendor.");
            if (!manager.hasPermission(device)) throw new IOException("USB permission required.");
            UsbInterface ptp = null;
            for (int i = 0; i < device.getInterfaceCount(); i++) {
                UsbInterface candidate = device.getInterface(i);
                if (candidate.getId() != 0 || candidate.getAlternateSetting() != 0) continue;
                if (ptp != null || candidate.getInterfaceClass() != UsbConstants.USB_CLASS_STILL_IMAGE ||
                        candidate.getInterfaceSubclass() != 1 || candidate.getInterfaceProtocol() != 1) {
                    throw new IOException("Expected a single PTP interface at index 0.");
                }
                ptp = candidate;
            }
            if (ptp == null) throw new IOException("No supported PTP interface.");
            UsbEndpoint input = null, output = null;
            for (int i = 0; i < ptp.getEndpointCount(); i++) {
                UsbEndpoint endpoint = ptp.getEndpoint(i);
                if (endpoint.getType() != UsbConstants.USB_ENDPOINT_XFER_BULK) continue;
                int size = endpoint.getMaxPacketSize();
                if (size <= 0 || size > 1024 || 16384 % size != 0) {
                    throw new IOException("Unsupported bulk packet size.");
                }
                if (endpoint.getDirection() == UsbConstants.USB_DIR_IN) {
                    if (input != null) throw new IOException("Ambiguous bulk input.");
                    input = endpoint;
                } else {
                    if (output != null) throw new IOException("Ambiguous bulk output.");
                    output = endpoint;
                }
            }
            if (input == null || output == null) throw new IOException("Missing PTP bulk endpoints.");

            UsbDeviceConnection connection = manager.openDevice(device);
            if (connection == null) throw new IOException("USB open failed.");
            try {
                if (!connection.claimInterface(ptp, false)) throw new IOException("USB interface not available.");
                return RecipeReader.read(new Claimed(connection, ptp, input, output), timeoutMillis);
            } finally {
                connection.close();
            }
        } catch (SecurityException denied) {
            throw new IOException("USB permission lost.");
        }
    }

    /** RecipeReader releases this claim. The enclosing finally also closes an unclaimed connection. */
    private static final class Claimed implements BulkTransport {
        private final UsbDeviceConnection connection;
        private final UsbInterface ptp;
        private final UsbEndpoint input, output;

        Claimed(UsbDeviceConnection connection, UsbInterface ptp, UsbEndpoint input, UsbEndpoint output) {
            this.connection = connection;
            this.ptp = ptp;
            this.input = input;
            this.output = output;
        }

        @Override public int send(byte[] command, int timeoutMillis) {
            return connection.bulkTransfer(output, command, command.length, timeoutMillis);
        }

        @Override public int receive(byte[] destination, int timeoutMillis) {
            return connection.bulkTransfer(input, destination, destination.length, timeoutMillis);
        }

        @Override public void close() throws IOException {
            if (!connection.releaseInterface(ptp)) throw new IOException("USB release not confirmed.");
        }
    }
}
