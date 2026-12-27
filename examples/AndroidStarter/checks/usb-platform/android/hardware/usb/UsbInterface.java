package android.hardware.usb;

public final class UsbInterface {
    int deviceClass = 6;
    int alternateSetting;
    int endpointCount = 2;
    int packetSize = 512;

    public int getId() { return 0; }
    public int getAlternateSetting() { return alternateSetting; }
    public int getInterfaceClass() { return deviceClass; }
    public int getInterfaceProtocol() { return 1; }
    public int getInterfaceSubclass() { return 1; }
    public int getEndpointCount() { return endpointCount; }
    public UsbEndpoint getEndpoint(int index) { return new UsbEndpoint(index == 0, packetSize); }
}
