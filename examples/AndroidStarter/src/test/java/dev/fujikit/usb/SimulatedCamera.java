package dev.fujikit.usb;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** JVM-only PTP target. Rejects unexpected commands and checks every transaction ID. */
public class SimulatedCamera implements BulkTransport {
    static final List<Integer> ALLOWED = Arrays.asList(0xD001, 0x5005, 0xD007, 0xD023, 0xD029,
            0xD030, 0xD320, 0xD321, 0xD008, 0x5015, 0xD032, 0xD01C, 0xD00B, 0xD00C);
    final List<Integer> commands = new ArrayList<>();
    final List<Integer> properties = new ArrayList<>();
    final List<Integer> timeouts = new ArrayList<>();
    private final Map<Integer, Integer> values = new LinkedHashMap<>();
    private byte[] pending = new byte[0];
    private int offset;
    int fragmentSize = Integer.MAX_VALUE;
    int closes;
    int mode = 6;
    String model = "X-T50", firmware = "1.32";
    String serial = "PRIVATE-SERIAL";
    boolean advertisesReads = true;

    public SimulatedCamera(Map<Integer, Integer> words) {
        for (Map.Entry<Integer, Integer> e : words.entrySet()) {
            if (!ALLOWED.contains(e.getKey()) || e.getValue() < 0 || e.getValue() > 65535) {
                throw new IllegalArgumentException("Expected a whitelisted unsigned property.");
            }
            values.put(e.getKey(), e.getValue());
        }
    }

    @Override public int send(byte[] command, int timeout) throws IOException {
        if (closes != 0 || timeout <= 0 || pending.length != offset) throw new AssertionError("Bad send.");
        timeouts.add(timeout);
        ByteBuffer in = ByteBuffer.wrap(command).order(ByteOrder.LITTLE_ENDIAN);
        if (in.getInt() != command.length || in.getShort() != 1) throw new AssertionError("Bad header.");
        int op = in.getShort() & 0xffff;
        int id = in.getInt();
        if (id != commands.size()) throw new AssertionError("Bad transaction id.");
        commands.add(op);
        int param = 0;
        switch (op) {
            case 0x1002:
                if (id != 0 || in.getInt() != 1) throw new AssertionError("Expected OpenSession(1) first.");
                break;
            case 0x1001:
                if (id != 1) throw new AssertionError("Expected GetDeviceInfo second.");
                break;
            case 0x1015:
                param = in.getInt();
                if (id < 2 || (id == 2 ? param != 0xD16E : !ALLOWED.contains(param))) {
                    throw new AssertionError("Property outside the approved read sequence.");
                }
                if (properties.contains(param)) throw new AssertionError("Replayed property.");
                properties.add(param);
                break;
            case 0x1003:
                if (id < 1 || commands.indexOf(op) != id) throw new AssertionError("Bad close.");
                break;
            default: throw new AssertionError("Forbidden command.");
        }
        if (in.hasRemaining()) throw new AssertionError("Unexpected parameters.");
        pending = reply(op, id, param);
        offset = 0;
        return command.length;
    }

    byte[] reply(int op, int id, int param) {
        if (op == 0x1001) return data(op, id, identity());
        if (op == 0x1015) {
            int value = param == 0xD16E ? mode : values.get(param);
            return data(op, id, new byte[] {(byte) value, (byte) (value >> 8)});
        }
        return response(id, 0x2001);
    }

    byte[] identity() {
        ByteBuffer out = little(2048);
        out.putShort((short) 100).putInt(0).putShort((short) 0).put((byte) 0).putShort((short) 0);
        out.putInt(1).putShort((short) (advertisesReads ? 0x1015 : 0x1001));
        out.putInt(0);
        out.putInt(values.size() + 1).putShort((short) 0xD16E);
        for (int code : values.keySet()) out.putShort((short) code);
        out.putInt(0).putInt(0);
        for (String s : Arrays.asList("FUJIFILM", model, firmware, serial)) {
            if (s == null) continue;
            if (s.isEmpty()) out.put((byte) 0);
            else out.put((byte) (s.length() + 1)).put(s.getBytes(StandardCharsets.UTF_16LE)).putShort((short) 0);
        }
        return Arrays.copyOf(out.array(), out.position());
    }

    private static ByteBuffer little(int size) {
        return ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN);
    }

    static byte[] data(int op, int id, byte[] payload) {
        int n = 12 + payload.length;
        return little(n + 12).putInt(n).putShort((short) 2).putShort((short) op).putInt(id)
                .put(payload).put(response(id, 0x2001)).array();
    }

    static byte[] response(int id, int code) {
        return little(12).putInt(12).putShort((short) 3).putShort((short) code).putInt(id).array();
    }

    @Override public int receive(byte[] destination, int timeout) throws IOException {
        if (closes != 0 || timeout <= 0 || destination.length != 16384) throw new AssertionError("Bad read.");
        timeouts.add(timeout);
        int count = Math.min(Math.min(fragmentSize, destination.length), pending.length - offset);
        if (count == 0) return -1;
        System.arraycopy(pending, offset, destination, 0, count);
        offset += count;
        return count;
    }

    @Override public void close() throws IOException { closes++; }
}
