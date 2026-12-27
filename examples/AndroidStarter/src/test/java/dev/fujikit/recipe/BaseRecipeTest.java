package dev.fujikit.recipe;

import java.util.Arrays;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static dev.fujikit.recipe.BaseRecipe.Evidence.DOCUMENTED;
import static dev.fujikit.recipe.BaseRecipe.Evidence.MENU_MATCHED;
import static dev.fujikit.recipe.BaseRecipe.Evidence.UNKNOWN;

/** Synthetic examples only. No JVM assertions flag or Android device needed. */
public final class BaseRecipeTest {
    private static final int[] IDS = {
            0xD001, 0x5005, 0xD007, 0xD023, 0xD029, 0xD030, 0xD320, 0xD321,
            0xD008, 0x5015, 0xD032, 0xD01C, 0xD00B, 0xD00C
    };
    private static final int[] WORDS = {
            11, 2, 200, 4, 1, 3, 0xfff6, 10, 20, 20, 20, 0x4000, 0xffff, 2
    };

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static void rejects(Class<? extends RuntimeException> type, Runnable operation) {
        try {
            operation.run();
        } catch (RuntimeException e) {
            if (type.isInstance(e)) return;
            throw e;
        }
        throw new AssertionError("Expected " + type.getSimpleName());
    }

    private static Map<Integer, Integer> sample() {
        Map<Integer, Integer> map = new LinkedHashMap<>();
        // Deliberately supply the fields in reverse order.
        for (int i = IDS.length - 1; i >= 0; i--) map.put(IDS[i], WORDS[i]);
        return map;
    }

    private static BaseRecipe decode(Map<Integer, Integer> map) {
        return BaseRecipe.decode("X-T50", "1.32", map);
    }

    private static BaseRecipe changed(int property, int word) {
        Map<Integer, Integer> map = sample();
        map.put(property, word);
        return decode(map);
    }

    private static void completeReading() {
        List<Integer> required = BaseRecipe.requiredProperties();
        check(required.size() == 14 && new HashSet<>(required).size() == 14, "allowlist");
        BaseRecipe result = decode(sample());
        check(result.scope == BaseRecipe.Scope.BASE_MANUAL, "scope");
        check(result.isFullyDecoded() && result.hasUnverifiedValues(), "WB shift remains unverified");
        check(result.observations().isEmpty() && result.fields().size() == 14, "exact coverage");
        String[] names = {"filmSimulation", "whiteBalance", "dynamicRange", "grain",
                "colorChrome", "colorChromeFxBlue", "highlightTone", "shadowTone", "color",
                "sharpness", "clarity", "highIsoNr", "wbShiftRed", "wbShiftBlue"};
        int[] expected = {11, 2, 200, 3, 0, 2, -1, 1, 2, 2, 2, -2, -1, 2};
        Map<String, Integer> profile = result.profileValues();
        check(profile.size() == names.length, "no exposure guesses");
        for (int i = 0; i < IDS.length; i++) {
            int id = IDS[i];
            BaseRecipe.Field f = result.field(id);
            check(required.get(i) == id && result.fields().get(i) == f, "stable order");
            check(f.property == id && f.word == WORDS[i] && f.key.equals(names[i]), "raw word");
            check(profile.get(names[i]) == expected[i], "profile value " + names[i]);
            check(f.evidence == (i < 12 ? MENU_MATCHED : DOCUMENTED), "evidence " + names[i]);
        }
        check("Classic Chrome".equals(result.field(0xD001).value), "simulation");
        check("Weak Large".equals(result.field(0xD023).value), "grain");
        check("DR200".equals(result.field(0xD007).value), "range");
        check("Auto".equals(result.field(0x5005).value), "WB");
        rejects(UnsupportedOperationException.class, required::clear);
        rejects(UnsupportedOperationException.class, result.fields()::clear);
        rejects(UnsupportedOperationException.class, profile::clear);
    }

    private static void scopeAndIsolation() {
        Map<Integer, Integer> map = sample();
        map.put(0xD18C, 1);
        map.put(0xD192, 12);
        map.put(0xD1A5, 0xffff);
        map.put(0x7777, 123);
        BaseRecipe first = decode(map);
        map.put(0xD192, 2);
        BaseRecipe second = decode(map);
        map.clear();
        check(first.observations().get(0xD192) == 12 && second.observations().get(0xD192) == 2, "copy");
        check(first.profileValues().equals(second.profileValues()), "selector block did not replace base");
        check(first.observations().get(0x7777) == 123 && first.observations().size() == 4, "extras");
        check(first.field(0xD18C) == null && first.field(0xD192) == null, "no slot fields");
        check(!BaseRecipe.isSelectorDependent(0xD18B) && !BaseRecipe.isSelectorDependent(0xD1A6), "block edges");
        for (int id = 0xD18C; id <= 0xD1A5; id++) {
            check(BaseRecipe.isSelectorDependent(id) && !BaseRecipe.requiredProperties().contains(id), "opaque");
        }
        rejects(UnsupportedOperationException.class, first.observations()::clear);
        for (int film = 1; film <= 20; film++) {
            BaseRecipe reading = changed(0xD001, film);
            boolean mono = Arrays.asList(6, 7, 8, 9, 10, 12, 13, 14, 15).contains(film);
            check(reading.profileValues().get("filmSimulation") == film, "film preserved");
            for (int id : new int[]{0xD029, 0xD030, 0xD008, 0xD00B, 0xD00C}) {
                check(reading.field(id).mayBeInactive == mono, "color activity");
            }
            check(reading.profileValues().get("color") == 2, "dormant color retained");
        }
    }

    private static void values() {
        int[] nr = {0x8000, 0x7000, 0x4000, 0x3000, 0x2000, 0x1000, 0, 0x6000, 0x5000};
        for (int i = -4; i <= 4; i++) {
            BaseRecipe.Field field = changed(0xD01C, nr[i + 4]).field(0xD01C);
            check(field.profileValue == i, "nonlinear noise reduction");
            check(field.evidence == (i == -2 || i == 0 ? MENU_MATCHED : DOCUMENTED), "NR evidence");
        }
        int[] grain = {0, 1, 2, 3, 4, 0, 0};
        for (int w = 1; w <= 7; w++) {
            BaseRecipe.Field field = changed(0xD023, w).field(0xD023);
            check(field.word == w && field.profileValue == grain[w - 1], "grain alias");
            check(field.evidence == (w == 4 || w == 6 ? MENU_MATCHED : DOCUMENTED), "grain evidence");
        }
        for (int id : new int[]{0xD320, 0xD321}) {
            for (int n = -20; n <= 40; n += 5) {
                BaseRecipe reading = changed(id, n & 0xffff);
                BaseRecipe.Field f = reading.field(id);
                check(reading.isFullyDecoded() && Double.parseDouble(f.value) == n / 10.0, "tone");
                if (n % 10 == 0) check(f.profileValue == n / 10, "whole step");
                else {
                    check(f.profileValue == null && f.evidence == DOCUMENTED, "no rounding");
                    rejects(IllegalStateException.class, reading::profileValues);
                }
            }
        }
        check(changed(0xD00B, 0xfff7).profileValues().get("wbShiftRed") == -9, "signed red");
        check(changed(0xD00C, 9).profileValues().get("wbShiftBlue") == 9, "blue");
        check(changed(0xD032, 0xffce).profileValues().get("clarity") == -5, "negative clarity");
        check(changed(0x5005, 0x8020).profileValues().get("whiteBalance") == 0x8020, "priority WB");
        for (int w : new int[]{0x8007, 0x8008, 0x8009, 0x800a}) {
            BaseRecipe reading = changed(0x5005, w);
            check(reading.field(0x5005).evidence == DOCUMENTED, "known mode");
            rejects(IllegalStateException.class, reading::profileValues);
        }
    }

    private static void malformedAndUnknown() {
        for (int id : IDS) {
            Map<Integer, Integer> map = sample();
            map.remove(id);
            map.put(0xD192, 11);
            rejects(IllegalArgumentException.class, () -> decode(map));
            map.put(id, null);
            rejects(IllegalArgumentException.class, () -> decode(map));
            rejects(IllegalArgumentException.class, () -> changed(id, -1));
            rejects(IllegalArgumentException.class, () -> changed(id, 65536));
            BaseRecipe unknown = changed(id, 0x7001);
            check(!unknown.isFullyDecoded() && unknown.field(id).evidence == UNKNOWN, "unknown word");
            check(unknown.field(id).value == null && unknown.field(id).word == 0x7001, "no guessing");
            rejects(IllegalStateException.class, unknown::profileValues);
        }
        for (int[] pair : new int[][]{{0xD007, 0xffff}, {0xD320, 41}, {0xD321, 0xffeb}, {0x5015, 5},
                {0xD00B, 10}, {0xD00C, 0xfff6}, {0xD01C, 0x7001}, {0xD008, 50}, {0xD032, 60}}) {
            rejects(IllegalStateException.class, changed(pair[0], pair[1])::profileValues);
        }
        rejects(IllegalArgumentException.class, () -> decode(null));
        rejects(IllegalArgumentException.class, () -> changed(0xD16E, 5));
        rejects(IllegalArgumentException.class, () -> changed(-1, 0));
        rejects(IllegalArgumentException.class, () -> changed(65536, 0));
        rejects(IllegalArgumentException.class, () -> BaseRecipe.decode("X-T5", "1.32", sample()));
        rejects(IllegalArgumentException.class, () -> BaseRecipe.decode("X-T50", "1.32 ", sample()));
        Map<Integer, Integer> duplicates = new IdentityHashMap<>(sample());
        // Integer.valueOf may cache any ID. Construct a distinct key reference for this test.
        addDistinctKey(duplicates);
        rejects(IllegalArgumentException.class, () -> decode(duplicates));
        Map<Integer, Integer> map = sample();
        map.put(null, 3);
        rejects(IllegalArgumentException.class, () -> decode(map));
    }

    @SuppressWarnings({"deprecation", "removal"})
    private static void addDistinctKey(Map<Integer, Integer> duplicates) {
        duplicates.put(new Integer(0xD001), 11);
    }

    public static void main(String[] args) {
        completeReading();
        scopeAndIsolation();
        values();
        malformedAndUnknown();
        System.out.println("X-T50 base decoder passed synthetic value, scope and refusal checks.");
    }
}
