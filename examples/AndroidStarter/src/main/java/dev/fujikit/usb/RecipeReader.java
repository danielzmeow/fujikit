package dev.fujikit.usb;

import java.io.Closeable;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** One camera, one session, one read of the base settings. No active-slot inference. */
public final class RecipeReader {
    private RecipeReader() {}

    private static final int INFO = 0x1001, OPEN = 0x1002, CLOSE = 0x1003, GET = 0x1015;
    private static final int OK = 0x2001, NOT_OPEN = 0x2003, UNSUPPORTED = 0x200A;
    private static final int USB_MODE = 0xD16E;
    private static final List<Integer> PROPERTIES = Collections.unmodifiableList(Arrays.asList(
            0xD001, 0x5005, 0xD007, 0xD023, 0xD029, 0xD030, 0xD320,
            0xD321, 0xD008, 0x5015, 0xD032, 0xD01C, 0xD00B, 0xD00C));

    /** The only property values requested besides the mandatory USB mode check. */
    public static List<Integer> properties() { return PROPERTIES; }

    public static final class Snapshot {
        public final String model;
        public final String firmware;
        /** Unsigned little-endian 16-bit words. Leave signed interpretation to the decoder. */
        public final Map<Integer, Integer> words;
        /** 0 = absent from DeviceInfo, 0x200A = advertised but unsupported on read. */
        public final Map<Integer, Integer> unavailable;

        private Snapshot(DeviceIdentity identity, Map<Integer, Integer> words,
                         Map<Integer, Integer> unavailable) {
            this.model = identity.model;
            this.firmware = identity.firmware;
            this.words = Collections.unmodifiableMap(new LinkedHashMap<>(words));
            this.unavailable = Collections.unmodifiableMap(new LinkedHashMap<>(unavailable));
        }
    }

    /** Failed PTP response. Does not contain the device serial, payload or user data. */
    public static final class Rejected extends IOException {
        private static final long serialVersionUID = 1L;
        public final int operation;
        public final int response;

        private Rejected(int operation, int response) {
            super("PTP 0x" + Integer.toHexString(operation) + " returned 0x" + Integer.toHexString(response));
            this.operation = operation;
            this.response = response;
        }
    }

    /** Blocking. The positive timeout covers all bulk I/O, including the closing handshake. */
    public static Snapshot read(BulkTransport transport, int timeoutMillis) throws IOException {
        return read(transport, timeoutMillis, new Clock() {
            @Override public long now() { return System.nanoTime(); }
        });
    }

    interface Clock { long now(); }

    static Snapshot read(BulkTransport transport, int timeoutMillis, Clock clock) throws IOException {
        try (BulkTransport channel = transport;
             Session session = new Session(channel, timeoutMillis, clock)) {
            return session.scan();
        }
    }

    private static final class Session implements Closeable {
        private final BulkTransport transport;
        private final Clock clock;
        private final long start;
        private final int budget;
        // Always accept whole USB packets, even when only a few header bytes remain.
        private final byte[] packet = new byte[16384];
        private int offset, used, nextID;
        private boolean owned, synchronizedWire = true;

        Session(BulkTransport transport, int timeoutMillis, Clock clock) {
            if (timeoutMillis <= 0) throw new IllegalArgumentException("Use a positive USB timeout.");
            this.transport = transport;
            this.clock = clock;
            this.start = clock.now();
            this.budget = timeoutMillis;
        }

        Snapshot scan() throws IOException {
            request(OPEN, 1);
            owned = true;
            DeviceIdentity identity = DeviceIdentity.parse(request(INFO));
            if (word(request(GET, USB_MODE)) != 6) {
                throw new IOException("Expected USB RAW CONV./BACKUP RESTORE mode.");
            }
            Map<Integer, Integer> words = new LinkedHashMap<>();
            Map<Integer, Integer> unavailable = new LinkedHashMap<>();
            for (int code : PROPERTIES) {
                if (!identity.advertises(code)) {
                    unavailable.put(code, 0);
                    continue;
                }
                try {
                    words.put(code, word(request(GET, code)));
                } catch (Rejected failure) {
                    if (failure.response != UNSUPPORTED) throw failure;
                    unavailable.put(code, failure.response);
                }
            }
            if (words.isEmpty()) throw new IOException("No base recipe values were available.");
            return new Snapshot(identity, words, unavailable);
        }

        @Override public void close() throws IOException {
            // Never close a session we did not open or guess the next transaction after a short I/O.
            if (owned && synchronizedWire) {
                owned = false;
                request(CLOSE);
            }
        }

        private int remaining() throws IOException {
            if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException("USB scan interrupted.");
            long elapsed = (clock.now() - start) / 1_000_000L;
            if (elapsed >= budget || elapsed < 0) throw new SocketTimeoutException("USB scan deadline exceeded.");
            return budget - (int) elapsed;  // Android interprets zero as an infinite wait.
        }

        private byte[] request(int operation, int... params) throws IOException {
            int transaction = nextID++;
            ByteBuffer command = little(12 + params.length * 4);
            command.putInt(command.capacity()).putShort((short) 1).putShort((short) operation).putInt(transaction);
            for (int parameter : params) command.putInt(parameter);
            synchronizedWire = false;
            if (transport.send(command.array(), remaining()) != command.capacity()) {
                throw new IOException("Incomplete PTP command. No retry.");
            }
            boolean expectsData = operation == INFO || operation == GET;
            byte[] data = null;
            while (true) {
                ByteBuffer header = ByteBuffer.wrap(take(12)).order(ByteOrder.LITTLE_ENDIAN);
                int length = header.getInt();
                int type = header.getShort() & 0xFFFF;
                int code = header.getShort() & 0xFFFF;
                if (header.getInt() != transaction || length < 12) {
                    throw new IOException("Bad PTP transaction or length.");
                }
                if (type == 2) {
                    int maximum = operation == INFO ? 65536 : 2;
                    if (!expectsData || data != null || code != operation || length - 12 > maximum) {
                        throw new IOException("Unexpected PTP data container.");
                    }
                    data = take(length - 12);
                    continue;
                }
                if (type != 3 || length > 32 || (length - 12) % 4 != 0) {
                    throw new IOException("Invalid PTP response.");
                }
                take(length - 12);
                if (offset != used || (code != OK && data != null)) {
                    throw new IOException("Conflicting PTP data or trailing bytes.");
                }
                remaining();
                synchronizedWire = true;
                if (code == NOT_OPEN) owned = false;
                if (code != OK) throw new Rejected(operation, code);
                if (expectsData && data == null) throw new IOException("Missing PTP data.");
                return data;
            }
        }

        private byte[] take(int count) throws IOException {
            byte[] result = new byte[count];
            int filled = 0;
            while (filled < count) {
                if (offset == used) {
                    offset = 0;
                    used = transport.receive(packet, remaining());
                    // One zero-length USB delimiter may follow a packet-aligned data phase.
                    if (used == 0) used = transport.receive(packet, remaining());
                    if (used < 1 || used > packet.length) throw new IOException("USB read failed or stalled.");
                }
                int size = Math.min(count - filled, used - offset);
                System.arraycopy(packet, offset, result, filled, size);
                filled += size;
                offset += size;
            }
            return result;
        }
    }

    private static ByteBuffer little(int size) {
        return ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN);
    }

    private static int word(byte[] data) throws IOException {
        if (data.length != 2) throw new IOException("Expected a 16-bit property.");
        return (data[0] & 255) | ((data[1] & 255) << 8);
    }
}
