package android.hardware.usb;

/** Test-only USB descriptors. */
public final class UsbDevice {
    int vendor = 0x04CB;
    final UsbInterface ptp = new UsbInterface();

    public int getVendorId() { return vendor; }
    public int getInterfaceCount() { return 1; }
    public UsbInterface getInterface(int index) {
        if (index != 0) throw new AssertionError();
        return ptp;
    }
}
