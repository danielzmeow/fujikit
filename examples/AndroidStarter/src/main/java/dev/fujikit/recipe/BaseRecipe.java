package dev.fujikit.recipe;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Offline interpretation of X-T50 1.32 base words in USB RAW CONV./BACKUP RESTORE.
 * This is a snapshot for review. No active custom slot or exposure settings can be inferred.
 * See RECIPE.md for sources, measurement limits and the profile projection.
 */
public final class BaseRecipe {
    public enum Scope { BASE_MANUAL }

    /** Evidence applies to this particular value on the reported body and firmware. */
    public enum Evidence { MENU_MATCHED, DOCUMENTED, UNKNOWN }

    public static final class Field {
        public final int property;
        /** Unsigned 16-bit word, including aliases and dormant values. */
        public final int word;
        /** Shutterline setting ID. */
        public final String key;
        /** Display text or null for an unknown code. */
        public final String value;
        /** Integer for a Shutterline profile, or null if this reading cannot be represented safely. */
        public final Integer profileValue;
        public final Evidence evidence;
        /** Color-dependent setting with a monochrome or unknown film simulation. */
        public final boolean mayBeInactive;

        private Field(int property, int word, String key, String value, Integer profileValue,
                      boolean matched, boolean mayBeInactive) {
            this.property = property;
            this.word = word;
            this.key = key;
            this.value = value;
            this.profileValue = profileValue;
            this.evidence = value == null ? Evidence.UNKNOWN :
                    (matched ? Evidence.MENU_MATCHED : Evidence.DOCUMENTED);
            this.mayBeInactive = mayBeInactive;
        }
    }

    public final String model;
    public final String firmware;
    public final Scope scope = Scope.BASE_MANUAL;
    private final List<Field> fields;
    private final Map<Integer, Integer> observations;

    private static final List<Integer> REQUIRED = Collections.unmodifiableList(Arrays.asList(
            0xD001, 0x5005, 0xD007, 0xD023, 0xD029, 0xD030, 0xD320, 0xD321,
            0xD008, 0x5015, 0xD032, 0xD01C, 0xD00B, 0xD00C));
    private static final String[] FILM = {
            null, "Provia", "Velvia", "Astia", "Pro Neg Hi", "Pro Neg Std",
            "Monochrome", "Monochrome+Ye", "Monochrome+R", "Monochrome+G", "Sepia",
            "Classic Chrome", "Acros", "Acros+Ye", "Acros+R", "Acros+G", "Eterna",
            "Classic Neg", "Eterna Bleach Bypass", "Nostalgic Neg", "Reala Ace"
    };
    private static final String[] GRAIN = {
            null, "Off", "Weak Small", "Strong Small", "Weak Large", "Strong Large", "Off", "Off"
    };
    private static final String[] EFFECT = { null, "Off", "Weak", "Strong" };
    // Indexed by the high nibble. The other 12 bits must all be zero.
    private static final int[] NOISE_REDUCTION = { 2, 1, 0, -1, -2, 4, 3, -3, -4 };

    private BaseRecipe(String model, String firmware, List<Field> fields, Map<Integer, Integer> opaque) {
        this.model = model;
        this.firmware = firmware;
        this.fields = Collections.unmodifiableList(fields);
        this.observations = Collections.unmodifiableMap(opaque);
    }

    public static List<Integer> requiredProperties() { return REQUIRED; }

    /** Never use this block to fill a base field, even if the apparent selector is 1. */
    public static boolean isSelectorDependent(int property) {
        return property >= 0xD18C && property <= 0xD1A5;
    }

    /** All fourteen base fields, in requiredProperties() order. */
    public List<Field> fields() { return fields; }

    /** Extra one-word observations only. The starter's USB reader never requests them. */
    public Map<Integer, Integer> observations() { return observations; }

    /** Returns null for properties outside the base allowlist. */
    public Field field(int property) {
        for (Field f : fields) if (f.property == property) return f;
        return null;
    }

    /** Whether all base words have known meanings. Half steps can still block profile export. */
    public boolean isFullyDecoded() {
        for (Field f : fields) if (f.evidence == Evidence.UNKNOWN) return false;
        return true;
    }

    public boolean hasUnverifiedValues() {
        for (Field f : fields) if (f.evidence != Evidence.MENU_MATCHED) return true;
        return false;
    }

    /**
     * Whole-profile review projection. No placeholder values or rounding. Keep this
     * object alongside the map for the raw words, evidence and potentially inactive settings.
     */
    public Map<String, Integer> profileValues() {
        Map<String, Integer> result = new LinkedHashMap<>();
        for (Field f : fields) {
            if (f.profileValue == null) {
                throw new IllegalStateException("Cannot represent " + f.key + " in an integer profile");
            }
            result.put(f.key, f.profileValue);
        }
        return Collections.unmodifiableMap(result);
    }

    /**
     * Decode one complete snapshot from the mode-checked reader. Both keys and values
     * must be unsigned 16-bit integers. Missing words never fall back to defaults.
     */
    public static BaseRecipe decode(String model, String firmware, Map<Integer, Integer> words) {
        if (!"X-T50".equals(model) || !"1.32".equals(firmware)) {
            throw new IllegalArgumentException("Only the X-T50 1.32 base mapping is defined");
        }
        if (words == null) throw new IllegalArgumentException("Missing property data");
        Map<Integer, Integer> copy = new LinkedHashMap<>();
        for (Map.Entry<?, ?> entry : words.entrySet()) {
            int id = unsigned(entry.getKey());
            int word = unsigned(entry.getValue());
            if (copy.put(id, word) != null) throw new IllegalArgumentException("Duplicate property");
        }
        if (copy.containsKey(0xD16E) && copy.get(0xD16E) != 6) {
            throw new IllegalArgumentException("Conflicting USB mode");
        }
        for (int id : REQUIRED) {
            if (!copy.containsKey(id)) {
                throw new IllegalArgumentException("Missing property 0x" + Integer.toHexString(id));
            }
        }
        int film = copy.get(0xD001);
        boolean colorUncertain = film == 0 || film >= FILM.length ||
                (film >= 6 && film <= 10) || (film >= 12 && film <= 15);
        List<Field> fields = new ArrayList<>(REQUIRED.size());
        for (int id : REQUIRED) fields.add(decodeField(id, copy.remove(id), colorUncertain));
        return new BaseRecipe(model, firmware, fields, copy);
    }

    private static int unsigned(Object value) {
        if (!(value instanceof Integer) || (Integer) value < 0 || (Integer) value > 0xffff) {
            throw new IllegalArgumentException("Expected an unsigned 16-bit property and value");
        }
        return (Integer) value;
    }

    private static String lookup(String[] labels, int word) {
        return word < labels.length ? labels[word] : null;
    }

    private static Field decodeField(int id, int w, boolean colorUncertain) {
        switch (id) {
            case 0xD001:
                String film = lookup(FILM, w);
                return new Field(id, w, "filmSimulation", film, film == null ? null : w,
                        w == 2 || w == 11 || w == 12, false);
            case 0x5005:
                String wb = whiteBalance(w);
                // Kelvin temperature and custom reference data are absent from this read.
                boolean incomplete = wb == null || (w >= 0x8007 && w <= 0x800a);
                return new Field(id, w, "whiteBalance", wb, incomplete ? null : w, w == 2 || w == 4, false);
            case 0xD007:
                // 0xffff can also mean D-Range Priority owns the setting. Do not invent Auto.
                boolean fixed = w == 100 || w == 200 || w == 400;
                return new Field(id, w, "dynamicRange", fixed ? "DR" + w : null,
                        fixed ? w : null, w == 200 || w == 400, false);
            case 0xD023:
                String grain = lookup(GRAIN, w);
                return new Field(id, w, "grain", grain, grain == null ? null : (w >= 6 ? 0 : w - 1),
                        w == 6 || w == 4, false);
            case 0xD029:
            case 0xD030:
                String effect = lookup(EFFECT, w);
                return new Field(id, w, id == 0xD029 ? "colorChrome" : "colorChromeFxBlue",
                        effect, effect == null ? null : w - 1, w == 1 || w == 3, colorUncertain);
            case 0xD320:
            case 0xD321:
                return dial(id, w, id == 0xD320 ? "highlightTone" : "shadowTone", -20, 40, 5, false);
            case 0xD008:
                return dial(id, w, "color", -40, 40, 10, colorUncertain);
            case 0x5015:
                return dial(id, w, "sharpness", -40, 40, 10, false);
            case 0xD032:
                return dial(id, w, "clarity", -50, 50, 10, false);
            case 0xD01C:
                int index = w >>> 12;
                Integer nr = (w & 0xfff) == 0 && index < NOISE_REDUCTION.length ? NOISE_REDUCTION[index] : null;
                return new Field(id, w, "highIsoNr", nr == null ? null : nr.toString(), nr,
                        w == 0x2000 || w == 0x4000, false);
            case 0xD00B:
            case 0xD00C:
                return dial(id, w, id == 0xD00B ? "wbShiftRed" : "wbShiftBlue", -9, 9, 1, colorUncertain);
            default:
                throw new AssertionError("Unmapped base property");
        }
    }

    private static Field dial(int id, int word, String key, int min, int max, int step, boolean inactive) {
        int signed = (short) word;
        if (signed < min || signed > max || signed % step != 0) {
            // Unknown words may be sentinels for a hidden setting. Retain them without guessing.
            return new Field(id, word, key, null, null, false, inactive);
        }
        if (step == 1) return new Field(id, word, key, Integer.toString(signed), signed, false, inactive);
        if (signed % 10 != 0) {
            String half = (signed < 0 ? "-" : "") + (Math.abs(signed) / 10) + ".5";
            return new Field(id, word, key, half, null, false, inactive);
        }
        int value = signed / 10;
        boolean matched = step == 5 ? Math.abs(value) == 1 : value == 2;
        return new Field(id, word, key, Integer.toString(value), value, matched, inactive);
    }

    private static String whiteBalance(int word) {
        switch (word) {
            case 2: return "Auto";
            case 4: return "Daylight";
            case 6: return "Incandescent";
            case 8: return "Underwater";
            case 0x8001: return "Fluorescent 1";
            case 0x8002: return "Fluorescent 2";
            case 0x8003: return "Fluorescent 3";
            case 0x8006: return "Shade";
            case 0x8007: return "Kelvin";
            case 0x8008: return "Custom 1";
            case 0x8009: return "Custom 2";
            case 0x800a: return "Custom 3";
            case 0x8020: return "Auto White Priority";
            case 0x8021: return "Auto Ambience";
            default: return null;
        }
    }
}
