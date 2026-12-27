package dev.fujikit;

import dev.fujikit.recipe.BaseRecipe;
import dev.fujikit.usb.RecipeReader;
import dev.fujikit.usb.SimulatedCamera;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;

/** A known set of synthetic USB responses, through the same parser as on Android. */
public final class Example {
    private Example() {}

    private static BaseRecipe read(Map<Integer, Integer> words) throws IOException {
        RecipeReader.Snapshot s = RecipeReader.read(new SimulatedCamera(words), 5000);
        if (!s.unavailable.isEmpty()) throw new IOException("Incomplete base recipe");
        return BaseRecipe.decode(s.model, s.firmware, s.words);
    }

    public static void main(String[] args) throws Exception {
        if (!RecipeReader.properties().equals(BaseRecipe.requiredProperties())) {
            throw new AssertionError("Transport and recipe property lists differ");
        }
        int[][] input = {
            {0xd001, 11}, {0x5005, 2}, {0xd007, 200}, {0xd023, 4},
            {0xd029, 1}, {0xd030, 3}, {0xd320, 0xfff6}, {0xd321, 10},
            {0xd008, 20}, {0x5015, 20}, {0xd032, 20}, {0xd01c, 0x4000},
            {0xd00b, 0xffff}, {0xd00c, 2}
        };
        Map<Integer, Integer> words = new LinkedHashMap<>();
        for (int[] row : input) words.put(row[0], row[1]);
        BaseRecipe r = read(words);
        System.out.println("SIMULATION | " + r.model + " " + r.firmware + " | " + r.scope);
        for (BaseRecipe.Field f : r.fields()) {
            System.out.printf("0x%04X  %-18s %-20s %s%n", f.property, f.key, f.value, f.evidence);
        }
        String expected = "{filmSimulation=11, whiteBalance=2, dynamicRange=200, grain=3, "
                + "colorChrome=0, colorChromeFxBlue=2, highlightTone=-1, shadowTone=1, "
                + "color=2, sharpness=2, clarity=2, highIsoNr=-2, wbShiftRed=-1, wbShiftBlue=2}";
        if (!r.profileValues().toString().equals(expected) || !r.hasUnverifiedValues()) {
            throw new AssertionError("Unexpected integer profile or evidence");
        }
        words.put(0xd320, 0xfffb);
        BaseRecipe half = read(words);
        if (!"-0.5".equals(half.field(0xd320).value)) throw new AssertionError("Lost half step");
        try {
            half.profileValues();
            throw new AssertionError("Rounded a half step");
        } catch (IllegalStateException expectedRefusal) {
            System.out.println("Kept -0.5 for review and refused integer export.");
        }
        words.remove(0xd320);
        try {
            read(words);
            throw new AssertionError("Defaulted a missing property");
        } catch (IOException expectedIncomplete) {
            if (!"Incomplete base recipe".equals(expectedIncomplete.getMessage())) throw expectedIncomplete;
        }
    }
}
