package dev.fujikit.usb;

import java.io.IOException;
import java.nio.BufferUnderflowException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

/** Read only the fields needed to gate a scan. Do not retain the device serial. */
final class DeviceIdentity {
    final String model;
    final String firmware;
    private final int[] properties;

    private DeviceIdentity(String model, String firmware, int[] properties) {
        this.model = model;
        this.firmware = firmware;
        this.properties = properties;
    }

    boolean advertises(int code) {
        for (int candidate : properties) if (candidate == code) return true;
        return false;
    }

    static DeviceIdentity parse(byte[] bytes) throws IOException {
        ByteBuffer input = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
        try {
            input.getShort(); // standard version
            input.getInt();   // vendor extension ID
            input.getShort(); // vendor extension version
            string(input);
            input.getShort(); // functional mode
            int[] operations = codes(input);
            codes(input);  // events
            int[] properties = codes(input);
            codes(input);  // capture formats
            codes(input);  // image formats
            String manufacturer = string(input);
            String model = string(input);
            String firmware = string(input);
            // Some cameras end the dataset immediately after firmware. If a serial
            // field starts, it must be a complete PTP string and the final field.
            if (input.hasRemaining()) string(input);
            if (input.hasRemaining()) throw new IOException("Trailing DeviceInfo data.");
            if (!("FUJIFILM".equalsIgnoreCase(manufacturer) ||
                    "FUJIFILM Corporation".equalsIgnoreCase(manufacturer)) ||
                    !("X-T50".equals(model) || "FUJIFILM X-T50".equals(model)) ||
                    !("1.32".equals(firmware) || "Ver1.32".equals(firmware))) {
                throw new IOException("This example covers FUJIFILM X-T50 firmware 1.32 only.");
            }
            for (int operation : operations) {
                if (operation == 0x1015) return new DeviceIdentity("X-T50", "1.32", properties);
            }
            throw new IOException("GetDevicePropValue is not advertised.");
        } catch (BufferUnderflowException invalid) {
            throw new IOException("Truncated PTP DeviceInfo.");
        }
    }

    private static int[] codes(ByteBuffer input) throws IOException {
        int count = input.getInt();
        if (count < 0 || count > input.remaining() / 2) throw new IOException("Invalid DeviceInfo list.");
        int[] result = new int[count];
        for (int i = 0; i < count; i++) result[i] = input.getShort() & 0xFFFF;
        return result;
    }

    private static String string(ByteBuffer input) throws IOException {
        int units = input.get() & 255;
        if (units == 0) return "";
        byte[] text = new byte[(units - 1) * 2];
        input.get(text);
        if (input.getShort() != 0) throw new IOException("Unterminated PTP string.");
        String decoded = StandardCharsets.UTF_16LE.newDecoder().decode(ByteBuffer.wrap(text)).toString();
        if (decoded.indexOf('\0') >= 0) throw new IOException("Embedded null in PTP string.");
        return decoded;
    }
}
