import dev.fujikit.recipe.BaseRecipe
import dev.fujikit.usb.RecipeReader
import dev.revaas.shutterline.profiles.CameraSettings
import dev.revaas.shutterline.ptp.CameraCodec

/** Exercise only the two pure codecs. No device, persistence or camera control. */
fun main() {
    val ids = listOf(0xD001, 0x5005, 0xD007, 0xD023, 0xD029, 0xD030, 0xD320, 0xD321,
        0xD008, 0x5015, 0xD032, 0xD01C, 0xD00B, 0xD00C)
    val baseline = listOf(11, 2, 200, 4, 1, 3, 0xfff6, 10, 20, 20, 20, 0x4000, 0xffff, 2)
    check(ids == BaseRecipe.requiredProperties() && ids == RecipeReader.properties())
    val words = ids.zip(baseline).toMap().toMutableMap()
    val template = BaseRecipe.decode("X-T50", "1.32", words)
    val noProjection = mutableSetOf(
        0x5005 to 0x8007, 0x5005 to 0x8008, 0x5005 to 0x8009, 0x5005 to 0x800a,
        0xD007 to 0xffff
    )
    var mapped = 0
    var bothNull = 0
    var stricter = 0
    for (id in ids) {
        val original = words.getValue(id)
        val key = template.field(id).key
        val setting = CameraSettings.byId.getValue(key)
        check(setting.ptpCode == id)
        var accepted = 0
        for (word in 0..65535) {
            words[id] = word
            val reading = BaseRecipe.decode("X-T50", "1.32", words)
            val field = reading.field(id)
            check(field.property == id && field.word == word && field.key == key)
            val theirs = CameraCodec.fromCamera(setting, word)
            val ours = field.profileValue
            when {
                theirs == null && ours == null -> bothNull++
                ours != null && theirs == ours -> {
                    check(reading.profileValues()[key] == ours)
                    mapped++
                    accepted++
                }
                ours == null && theirs == word && noProjection.remove(id to word) -> {
                    val failure = runCatching { reading.profileValues() }.exceptionOrNull()
                    check(failure is IllegalStateException)
                    println("Review only: %04X = %04X".format(id, word))
                    stricter++
                }
                else -> error("Unexpected discrepancy at %04X = %04X".format(id, word))
            }
        }
        println("%04X %-20s %3d shared integer mappings".format(id, key, accepted))
        words[id] = original
    }
    check(mapped == 136 && bothNull == 917363 && stricter == 5 && noProjection.isEmpty())
    println("PASS: ${mapped + bothNull + stricter} single-word cases. " +
        "$mapped integer matches, $bothNull joint refusals, $stricter review-only exceptions.")
}
