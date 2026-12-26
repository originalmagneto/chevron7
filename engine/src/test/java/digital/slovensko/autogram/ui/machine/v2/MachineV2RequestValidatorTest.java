package digital.slovensko.autogram.ui.machine.v2;

import com.google.gson.JsonParser;
import digital.slovensko.autogram.ui.machine.MachineProtocolException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

import java.nio.file.Files;
import java.nio.file.Path;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class MachineV2RequestValidatorTest {
    @TempDir
    Path temporaryDirectory;

    @Test
    void acceptsXadesBaselineBWithoutTimestampForAPdf() throws Exception {
        var pdf = Files.writeString(temporaryDirectory.resolve("source.pdf"), "%PDF-1.7\n%%EOF").toRealPath();

        assertDoesNotThrow(() -> MachineV2RequestValidator.validateSign(signPayload("XAdES_BASELINE_B", pdf)));
    }

    /// The QTS switch off signs a plain PDF without a timestamp.
    @Test
    void acceptsPadesBaselineBForAPlainPdf() throws Exception {
        var pdf = Files.writeString(temporaryDirectory.resolve("source.pdf"), "%PDF-1.7\n%%EOF").toRealPath();

        assertDoesNotThrow(() -> MachineV2RequestValidator.validateSign(signPayload("PAdES_BASELINE_B", pdf)));
    }

    /// Baseline B names no timestamp authority.
    @Test
    void rejectsBaselineBThatAsksForATimestamp() throws Exception {
        var pdf = Files.writeString(temporaryDirectory.resolve("source.pdf"), "%PDF-1.7\n%%EOF").toRealPath();
        var payload = signPayload("PAdES_BASELINE_B", pdf);
        payload.getAsJsonObject("timestamp").addProperty("required", true);

        assertThrows(MachineProtocolException.class, () -> MachineV2RequestValidator.validateSign(payload));
    }

    @ParameterizedTest
    @ValueSource(strings = { "attachments", "appendClause", "unknown" })
    void rejectsUnsupportedFileFields(String field) throws Exception {
        var pdf = Files.writeString(temporaryDirectory.resolve("source.pdf"), "%PDF-1.7\n%%EOF").toRealPath();
        var payload = signPayload("PAdES_BASELINE_B", pdf);
        var file = payload.getAsJsonArray("files").get(0).getAsJsonObject();
        file.add(field, JsonParser.parseString("[{}]"));

        assertThrows(MachineProtocolException.class, () -> MachineV2RequestValidator.validateSign(payload));
    }

    @ParameterizedTest
    @ValueSource(strings = { "4294967297", "-4294967295", "2147483648", "1.5", "0", "1e100" })
    void rejectsInvalidAppearancePagesWithoutNarrowing(String page) throws Exception {
        var pdf = Files.writeString(temporaryDirectory.resolve("source.pdf"), "%PDF-1.7\n%%EOF").toRealPath();
        var png = Files.write(temporaryDirectory.resolve("stamp.png"),
                new byte[] { (byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A }).toRealPath();
        var payload = signPayload("PAdES_BASELINE_B", pdf);
        var appearance = JsonParser.parseString("""
                {"page":1.0,"originX":0,"originY":0,"width":72,"height":24,"signingTime":"2026-01-01T10:00:00Z"}
                """).getAsJsonObject();
        appearance.addProperty("renderedPngPath", png.toString());
        payload.getAsJsonArray("files").get(0).getAsJsonObject().add("visibleAppearance", appearance);
        var validated = MachineV2RequestValidator.validateSign(payload);
        assertEquals(1, validated.files().getFirst().appearance().appearance().page());

        appearance.add("page", JsonParser.parseString(page));
        assertThrows(MachineProtocolException.class, () -> MachineV2RequestValidator.validateSign(payload));
    }

    private com.google.gson.JsonObject signPayload(String level, Path source) throws Exception {
        var target = temporaryDirectory.toRealPath().resolve("signed.out");
        return JsonParser.parseString("""
                {"driver":"fake","certificateSerial":"123","pin":"1234","signatureLevel":"%s",
                 "timestamp":{"required":false,"servers":[]},
                 "files":[{"id":"one","source":"%s","target":"%s"}]}
                """.formatted(level, source, target)).getAsJsonObject();
    }
}
