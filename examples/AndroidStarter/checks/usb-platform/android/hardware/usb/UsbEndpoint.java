package android.hardware.usb;

public final class UsbEndpoint {
    private final boolean input;
    private final int packetSize;

    UsbEndpoint(boolean input, int packetSize) {
        this.input = input;
        this.packetSize = packetSize;
    }

    public int getType() { return 2; }
    public int getDirection() { return input ? 128 : 0; }
    public int getMaxPacketSize() { return packetSize; }
}
