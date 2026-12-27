package android.hardware.usb;

public final class UsbManager {
    boolean granted = true;
    boolean available = true;
    int opens;
    final UsbDeviceConnection connection = new UsbDeviceConnection();

    public boolean hasPermission(UsbDevice device) { return granted; }
    public UsbDeviceConnection openDevice(UsbDevice device) {
        opens++;
        return available ? connection : null;
    }
}
