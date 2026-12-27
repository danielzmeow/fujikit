package dev.fujikit.usb;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.net.SocketTimeoutException;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/** Plain JVM tests. No framework, camera, Android runtime or enabled assertions required. */
public final class RecipeReaderTest {
    private static final Map<Integer, Integer> ONE = Collections.singletonMap(0xD001, 11);
    private static final int OPEN = 0x1002, CLOSE = 0x1003, INFO = 0x1001, GET = 0x1015;
    private static final int BUDGET = 5000;

    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }

    private static IOException failure(SimulatedCamera device) throws Exception {
        try {
            RecipeReader.read(device, BUDGET);
            throw new AssertionError("Unexpected snapshot from a failed transaction.");
        } catch (IOException e) {
            check(device.closes == 1);
            check(!e.toString().contains("PRIVATE"));
            return e;
        }
    }

    private static void success() throws Exception {
        check(RecipeReader.properties().equals(SimulatedCamera.ALLOWED));
        Map<Integer, Integer> values = new LinkedHashMap<>();
        for (int i : SimulatedCamera.ALLOWED) values.put(i, i ^ 0xFFFF);
        values.put(0xD320, 0xFFF6);
        for (int fragment : new int[] {1, 2, 7, 12, 13, 16, 64, 512, 16384}) {
            SimulatedCamera camera = new SimulatedCamera(values);
            camera.fragmentSize = fragment;
            RecipeReader.Snapshot result = RecipeReader.read(camera, BUDGET);
            check(result.words.equals(values) && result.unavailable.isEmpty());
            check(result.model.equals("X-T50") && result.firmware.equals("1.32"));
            check(camera.commands.size() == 18 && camera.closes == 1);
            check(camera.commands.get(0) == OPEN && camera.commands.get(1) == INFO);
            check(camera.commands.get(17) == CLOSE && camera.properties.get(0) == 0xD16E);
            check(camera.properties.subList(1, 15).equals(SimulatedCamera.ALLOWED));
            try {
                result.words.put(0xD001, 0);
                throw new AssertionError("Mutable snapshot.");
            } catch (UnsupportedOperationException expected) { /* Immutable. */ }
        }
    }

    private static void missing() throws Exception {
        Map<Integer, Integer> values = new LinkedHashMap<>(ONE);
        values.put(0xD007, 400);
        SimulatedCamera partial = new SimulatedCamera(values) {
            @Override byte[] reply(int op, int id, int param) {
                return param == 0xD007 ? response(id, 0x200A) : super.reply(op, id, param);
            }
        };
        RecipeReader.Snapshot result = RecipeReader.read(partial, BUDGET);
        check(result.words.equals(ONE) && result.unavailable.size() == 13);
        check(result.unavailable.get(0xD007) == 0x200A && result.unavailable.get(0xD00B) == 0);
        check(partial.properties.equals(Arrays.asList(0xD16E, 0xD001, 0xD007)));
        failure(new SimulatedCamera(Collections.emptyMap()));
    }

    private static void exactIdentityAliases() throws Exception {
        for (String model : Arrays.asList("X-T50", "FUJIFILM X-T50")) {
            for (String firmware : Arrays.asList("1.32", "Ver1.32")) {
                for (String serial : new String[] {null, "", "PRIVATE-SERIAL"}) {
                    SimulatedCamera camera = new SimulatedCamera(ONE);
                    camera.model = model;
                    camera.firmware = firmware;
                    camera.serial = serial;
                    RecipeReader.Snapshot sample = RecipeReader.read(camera, BUDGET);
                    check(sample.model.equals("X-T50") && sample.firmware.equals("1.32"));
                    check(sample.words.equals(ONE) && camera.closes == 1);
                }
            }
        }
        for (String spelling : Arrays.asList("XT50", "x-t50", "FUJIFILM X-T50 ", "FUJIFILM X-T50 II")) {
            SimulatedCamera camera = new SimulatedCamera(ONE);
            camera.model = spelling;
            failure(camera);
            check(camera.properties.isEmpty());
        }
        for (String version : Arrays.asList("ver1.32", "Ver 1.32", "Ver1.320", "1.32beta", "")) {
            SimulatedCamera camera = new SimulatedCamera(ONE);
            camera.firmware = version;
            failure(camera);
            check(camera.properties.isEmpty());
        }
        SimulatedCamera truncated = new SimulatedCamera(ONE) {
            @Override byte[] identity() {
                byte[] info = super.identity();
                byte[] partial = Arrays.copyOf(info, info.length + 1);
                partial[info.length] = 3; // optional serial started, but no string bytes
                return partial;
            }
        };
        truncated.serial = null;
        failure(truncated);
        check(truncated.properties.isEmpty());
    }

    private static void gate() throws Exception {
        SimulatedCamera model = new SimulatedCamera(ONE);
        model.model = "PRIVATE-OTHER";
        SimulatedCamera firmware = new SimulatedCamera(ONE);
        firmware.firmware = "1.33";
        SimulatedCamera noReads = new SimulatedCamera(ONE);
        noReads.advertisesReads = false;
        for (SimulatedCamera camera : Arrays.asList(model, firmware, noReads)) {
            failure(camera);
            check(camera.commands.equals(Arrays.asList(OPEN, INFO, CLOSE)));
        }
        SimulatedCamera mode = new SimulatedCamera(ONE);
        mode.mode = 5;
        failure(mode);
        check(mode.commands.equals(Arrays.asList(OPEN, INFO, GET, CLOSE)));
        check(mode.properties.equals(Collections.singletonList(0xD16E)));
        for (int fault = 0; fault < 4; fault++) {
            final int scenario = fault;
            SimulatedCamera bad = new SimulatedCamera(ONE) {
                @Override byte[] identity() {
                    byte[] info = super.identity();
                    switch (scenario) {
                        case 0: return Arrays.copyOf(info, info.length - 1);
                        case 1: return Arrays.copyOf(info, info.length + 1);
                        case 2: Arrays.fill(info, 11, 15, (byte) 0xFF); break;
                        default: info[info.length - 1] = 1;
                    }
                    return info;
                }
            };
            failure(bad);
            check(bad.properties.isEmpty());
        }
    }

    private static void ownership() throws Exception {
        for (int target : new int[] {0, 1, 2, 3, 4}) {
            int code = target == 0 ? 0x201E : (target == 2 ? 0x200A : 0x2019);
            SimulatedCamera rejected = new SimulatedCamera(ONE) {
                @Override byte[] reply(int op, int id, int param) {
                    return id == target ? response(id, code) : super.reply(op, id, param);
                }
            };
            IOException error = failure(rejected);
            check(error instanceof RecipeReader.Rejected);
            check(((RecipeReader.Rejected) error).response == code);
            check(rejected.commands.size() == target + (target == 0 || target == 4 ? 1 : 2));
            check(rejected.commands.contains(CLOSE) == (target != 0));
        }
        SimulatedCamera lost = new SimulatedCamera(ONE) {
            @Override byte[] reply(int op, int id, int param) {
                return id == 2 ? response(id, 0x2003) : super.reply(op, id, param);
            }
        };
        failure(lost);
        check(!lost.commands.contains(CLOSE));
        SimulatedCamera failedRelease = new SimulatedCamera(ONE) {
            @Override public void close() throws IOException {
                super.close();
                throw new IOException("Release failed.");
            }
        };
        failure(failedRelease);
        check(failedRelease.commands.contains(CLOSE));
    }

    private static void badFrames() throws Exception {
        for (int fault = 0; fault < 12; fault++) {
            final int scenario = fault;
            SimulatedCamera circuit = new SimulatedCamera(ONE) {
                @Override byte[] reply(int op, int id, int param) {
                    byte[] valid = super.reply(op, id, param);
                    if (id != 3) return valid;
                    switch (scenario) {
                        case 0: valid[8]++; break;  // stale transaction ID
                        case 1: valid[6]++; break;  // wrong data opcode
                        case 2: valid[4] = 4; break; // event
                        case 3: valid[0] = 11; break;
                        case 4: valid[3] = 127; break;
                        case 5: return Arrays.copyOf(valid, valid.length - 1);
                        case 6: return Arrays.copyOf(valid, valid.length + 1);
                        case 7: valid[14 + 4] = 2; break;  // duplicate data
                        case 8: valid[14 + 8]++; break;    // wrong response ID
                        case 9: valid[14] = 13; break;     // odd response length
                        case 10: valid[14 + 6] = 10; break; // conflicting response
                        default: return Arrays.copyOf(valid, 14);
                    }
                    return valid;
                }
            };
            failure(circuit);
            check(circuit.commands.equals(Arrays.asList(OPEN, INFO, GET, GET)));
        }
        for (int length : new int[] {-1, 0, 1, 3, 4}) {
            failure(new SimulatedCamera(ONE) {
                @Override byte[] reply(int op, int id, int param) {
                    if (id != 3) return super.reply(op, id, param);
                    return length < 0 ? response(id, 0x2001) : data(op, id, new byte[length]);
                }
            });
        }
    }

    private static void transportFailures() throws Exception {
        SimulatedCamera shortSend = new SimulatedCamera(ONE) {
            @Override public int send(byte[] command, int timeout) throws IOException {
                return super.send(command, timeout) - 1;
            }
        };
        failure(shortSend);
        check(shortSend.commands.equals(Collections.singletonList(OPEN)));
        for (int count : new int[] {-1, 0, 16385}) {
            SimulatedCamera bad = new SimulatedCamera(ONE) {
                @Override public int receive(byte[] destination, int timeout) { return count; }
            };
            failure(bad);
            check(bad.commands.size() == 1);
        }
        SimulatedCamera delimiter = new SimulatedCamera(ONE) {
            private boolean sent;
            @Override public int receive(byte[] destination, int timeout) throws IOException {
                if (commands.size() == 2 && !sent) {
                    sent = true;
                    return 0;
                }
                return super.receive(destination, timeout);
            }
        };
        check(RecipeReader.read(delimiter, BUDGET).words.equals(ONE));
    }

    private static void deadline() throws Exception {
        SimulatedCamera slow = new SimulatedCamera(ONE);
        slow.fragmentSize = 1;
        RecipeReader.Clock ticking = new RecipeReader.Clock() {
            long ns;
            @Override public long now() { return ns += 1_000_000; }
        };
        try {
            RecipeReader.read(slow, 20, ticking);
            throw new AssertionError("Deadline reset per transfer.");
        } catch (SocketTimeoutException expected) {
            check(slow.closes == 1 && !slow.commands.contains(CLOSE));
            check(slow.timeouts.get(0) == 19 && slow.timeouts.get(slow.timeouts.size() - 1) == 1);
        }
        SimulatedCamera cancelled = new SimulatedCamera(ONE);
        Thread.currentThread().interrupt();
        try {
            check(failure(cancelled) instanceof InterruptedIOException);
            check(cancelled.commands.isEmpty());
        } finally {
            Thread.interrupted();
        }
        SimulatedCamera invalid = new SimulatedCamera(ONE);
        try {
            RecipeReader.read(invalid, 0);
            throw new AssertionError("Accepted zero timeout.");
        } catch (IllegalArgumentException expected) {
            check(invalid.closes == 1 && invalid.commands.isEmpty());
        }
    }

    public static void main(String[] args) throws Exception {
        success();
        missing();
        exactIdentityAliases();
        gate();
        ownership();
        badFrames();
        transportFailures();
        deadline();
        System.out.println("USB reader passed: exact commands, ownership, identity, framing, faults and deadlines.");
    }
}
