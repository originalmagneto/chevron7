package digital.slovensko.autogram.drivers;

import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.regex.Pattern;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class PKCS11TokenPresenceProbeTest {
    @Test
    void emptyReaderThenCardUsesSlotOne() {
        assertEquals(1, PKCS11TokenPresenceProbe.slotListIndexOf(new long[]{1, 2}, new long[]{2}));
    }

    @Test
    void singleReaderUsesSlotZero() {
        assertEquals(0, PKCS11TokenPresenceProbe.slotListIndexOf(new long[]{7}, new long[]{7}));
    }

    @Test
    void noTokenReturnsUnset() {
        assertEquals(-1, PKCS11TokenPresenceProbe.slotListIndexOf(new long[]{1, 2}, new long[]{}));
        assertEquals(-1, PKCS11TokenPresenceProbe.slotListIndexOf(new long[]{1}, null));
    }

    @Test
    void missingLibraryKeepsTheUnknownResult() {
        var missing = Path.of("/nonexistent/chevron7/libpkcs11-missing.so");
        assertEquals(Optional.empty(), PKCS11TokenPresenceProbe.tokenPresent(missing));
        assertEquals(OptionalInt.empty(), PKCS11TokenPresenceProbe.firstTokenSlotIndex(missing));
        assertEquals(java.util.List.of(), PKCS11TokenPresenceProbe.occupiedSlots(missing));
    }

    @Test
    void unloadableLibraryKeepsTheUnknownResult() throws IOException {
        var notALibrary = Files.createTempFile("chevron7-not-a-library", ".so");
        try {
            Files.writeString(notALibrary, "not a shared library");
            assertEquals(Optional.empty(), PKCS11TokenPresenceProbe.tokenPresent(notALibrary));
            assertEquals(OptionalInt.empty(), PKCS11TokenPresenceProbe.firstTokenSlotIndex(notALibrary));
            assertEquals(java.util.List.of(), PKCS11TokenPresenceProbe.occupiedSlots(notALibrary));
        } finally {
            Files.deleteIfExists(notALibrary);
        }
    }

    /**
     * catch (Throwable) also catches Errors such as OutOfMemoryError and linkage errors.
     * The probe may catch Throwable in one place only, invoke(), and only to rethrow
     * Errors. Every probe method catches Exception and logs unexpected failures.
     */
    @Test
    void probeNeverSwallowsThrowable() throws IOException {
        var source = Files.readString(Path.of(
                "src/main/java/digital/slovensko/autogram/drivers/PKCS11TokenPresenceProbe.java"));
        var throwableCatch = Pattern.compile("catch\\s*\\(\\s*(?:final\\s+)?(?:java\\.lang\\.)?Throwable\\b");
        var errorRethrow = Pattern.compile("catch\\s*\\(\\s*(?:java\\.lang\\.)?Error\\s+\\w+\\s*\\)\\s*\\{\\s*throw\\s+\\w+\\s*;");
        var catches = throwableCatch.matcher(source).results().count();
        assertEquals(1, catches,
                "PKCS11TokenPresenceProbe may catch Throwable only in invoke(), which rethrows Errors. "
                        + "Catch Exception instead and log it with logProbeFailure.");
        assertTrue(errorRethrow.matcher(source).find(),
                "The Throwable catch in invoke() must rethrow Errors: put catch (Error error) { throw error; } before it.");
        assertTrue(source.contains("catch (Exception"), "expected the probe to catch Exception");
    }
}
