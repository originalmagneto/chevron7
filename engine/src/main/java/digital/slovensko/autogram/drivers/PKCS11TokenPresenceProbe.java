package digital.slovensko.autogram.drivers;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.OptionalInt;

final class PKCS11TokenPresenceProbe {
    private static final Logger logger = LoggerFactory.getLogger(PKCS11TokenPresenceProbe.class);
    private static final long CKR_OK = 0L;
    private static final long CKR_CRYPTOKI_ALREADY_INITIALIZED = 0x191L;
    private static final FunctionDescriptor INITIALIZE_OR_FINALIZE = FunctionDescriptor.of(
            ValueLayout.JAVA_LONG, ValueLayout.ADDRESS);
    private static final FunctionDescriptor GET_SLOT_LIST = FunctionDescriptor.of(ValueLayout.JAVA_LONG,
            ValueLayout.JAVA_BYTE, ValueLayout.ADDRESS, ValueLayout.ADDRESS);

    private static final FunctionDescriptor GET_TOKEN_INFO = FunctionDescriptor.of(ValueLayout.JAVA_LONG,
            ValueLayout.JAVA_LONG, ValueLayout.ADDRESS);
    // CK_TOKEN_INFO has four fixed character fields (32, 32, 16, 16) before CK_FLAGS.
    private static final long TOKEN_FLAGS_OFFSET = 96;
    private static final long PROTECTED_AUTHENTICATION_PATH = 0x100L;

    record TokenSlot(long id, String label, String fingerprint, boolean protectedAuthenticationPath) {}

    private PKCS11TokenPresenceProbe() {
    }

    static Optional<Boolean> tokenPresent(Path libraryPath) {
        try (var arena = Arena.ofConfined()) {
            var session = open(libraryPath, arena);
            if (session == null) {
                return Optional.empty();
            }
            try {
                return Optional.of(slotIds(session, arena, true).length > 0);
            } finally {
                session.close();
            }
        } catch (Exception exception) {
            // Catch Exception, not Throwable: Errors such as OutOfMemoryError still propagate.
            // invoke() rethrows Errors from the native calls.
            logProbeFailure("tokenPresent", libraryPath, exception);
            return Optional.empty();
        }
    }

    /**
     * SunPKCS11 {@code slotListIndex} into {@code C_GetSlotList(false)}.
     * I.CA SecureStore often exposes an empty reader at 0 and the card at 1, but a
     * single reader puts the card at 0: hardcoded 1 then yields CKR_TOKEN_NOT_RECOGNIZED.
     */
    static OptionalInt firstTokenSlotIndex(Path libraryPath) {
        try (var arena = Arena.ofConfined()) {
            var session = open(libraryPath, arena);
            if (session == null) {
                return OptionalInt.empty();
            }
            try {
                var allSlots = slotIds(session, arena, false);
                var tokenSlots = slotIds(session, arena, true);
                var index = slotListIndexOf(allSlots, tokenSlots);
                return index >= 0 ? OptionalInt.of(index) : OptionalInt.empty();
            } finally {
                session.close();
            }
        } catch (Exception exception) {
            logProbeFailure("firstTokenSlotIndex", libraryPath, exception);
            return OptionalInt.empty();
        }
    }

    static List<TokenSlot> occupiedSlots(Path libraryPath) {
        try (var arena = Arena.ofConfined()) {
            var session = open(libraryPath, arena);
            if (session == null) return List.of();
            try {
                var results = new ArrayList<TokenSlot>();
                var info = arena.allocate(208, ValueLayout.JAVA_LONG.byteAlignment());
                for (long id : slotIds(session, arena, true)) {
                    if (id < 0 || id > Integer.MAX_VALUE) continue;
                    if (session.getTokenInfo == null || invoke(session.getTokenInfo, id, info) != CKR_OK) {
                        results.add(new TokenSlot(id, "", "", false));
                        continue;
                    }
                    var label = new String(info.asSlice(0, 32).toArray(ValueLayout.JAVA_BYTE), StandardCharsets.UTF_8)
                            .replaceAll("[\\p{Cc}\\p{Cf}]", "").strip();
                    var flags = info.get(ValueLayout.JAVA_LONG, TOKEN_FLAGS_OFFSET);
                    var fingerprint = MessageDigest.getInstance("SHA-256")
                            .digest(info.asSlice(32, 64).toArray(ValueLayout.JAVA_BYTE));
                    results.add(new TokenSlot(id, label, HexFormat.of().formatHex(fingerprint),
                            (flags & PROTECTED_AUTHENTICATION_PATH) != 0));
                }
                return List.copyOf(results);
            } finally {
                session.close();
            }
        } catch (Exception exception) {
            logProbeFailure("occupiedSlots", libraryPath, exception);
            return List.of();
        }
    }

    /**
     * A missing library makes SymbolLookup.libraryLookup throw IllegalArgumentException;
     * that is the ordinary "driver not installed" case and stays quiet. Any other
     * failure, such as a library file that cannot be loaded or lacks the PKCS#11 symbols,
     * is unexpected and is logged.
     */
    private static void logProbeFailure(String probe, Path libraryPath, Exception exception) {
        if (exception instanceof IllegalArgumentException && !Files.isRegularFile(libraryPath)) {
            return;
        }
        logger.warn("PKCS#11 probe {} failed for {}: {}", probe, libraryPath, exception.toString());
    }

    static int slotListIndexOf(long[] allSlots, long[] tokenSlots) {
        if (allSlots == null || tokenSlots == null || tokenSlots.length == 0) {
            return -1;
        }
        var slotId = tokenSlots[0];
        for (var i = 0; i < allSlots.length; i++) {
            if (allSlots[i] == slotId) {
                return i;
            }
        }
        return -1;
    }


    private static Session open(Path libraryPath, Arena arena) throws Exception {
        var symbols = SymbolLookup.libraryLookup(libraryPath, arena);
        var initialize = downcall(symbols, "C_Initialize", INITIALIZE_OR_FINALIZE);
        var getSlotList = downcall(symbols, "C_GetSlotList", GET_SLOT_LIST);
        var finalize = downcall(symbols, "C_Finalize", INITIALIZE_OR_FINALIZE);
        var initializeResult = invoke(initialize, MemorySegment.NULL);
        if (initializeResult != CKR_OK && initializeResult != CKR_CRYPTOKI_ALREADY_INITIALIZED) {
            return null;
        }
        var tokenInfo = symbols.find("C_GetTokenInfo")
                .map(address -> Linker.nativeLinker().downcallHandle(address, GET_TOKEN_INFO)).orElse(null);
        return new Session(getSlotList, tokenInfo, finalize, initializeResult == CKR_OK);
    }

    private static long[] slotIds(Session session, Arena arena, boolean tokenPresent) throws Exception {
        var slotCount = arena.allocate(ValueLayout.JAVA_LONG);
        var present = tokenPresent ? (byte) 1 : (byte) 0;
        if (invoke(session.getSlotList, present, MemorySegment.NULL, slotCount) != CKR_OK) {
            return new long[0];
        }
        var count = slotCount.get(ValueLayout.JAVA_LONG, 0);
        if (count <= 0) {
            return new long[0];
        }
        var buffer = arena.allocate(ValueLayout.JAVA_LONG, count);
        if (invoke(session.getSlotList, present, buffer, slotCount) != CKR_OK) {
            return new long[0];
        }
        count = slotCount.get(ValueLayout.JAVA_LONG, 0);
        var ids = new long[(int) count];
        for (var i = 0; i < ids.length; i++) {
            ids[i] = buffer.getAtIndex(ValueLayout.JAVA_LONG, i);
        }
        return ids;
    }

    private static MethodHandle downcall(SymbolLookup symbols, String name, FunctionDescriptor descriptor) {
        var address = symbols.find(name).orElseThrow();
        return Linker.nativeLinker().downcallHandle(address, descriptor);
    }

    /**
     * MethodHandle.invokeWithArguments declares throws Throwable. Errors such as
     * OutOfMemoryError are rethrown; any other Throwable is wrapped so callers can
     * catch Exception without also swallowing Errors.
     */
    private static long invoke(MethodHandle handle, Object... arguments) throws Exception {
        try {
            return (long) handle.invokeWithArguments(arguments);
        } catch (Error error) {
            throw error;
        } catch (Throwable throwable) {
            if (throwable instanceof Exception exception) {
                throw exception;
            }
            throw new IllegalStateException("PKCS#11 call failed", throwable);
        }
    }

    private record Session(MethodHandle getSlotList, MethodHandle getTokenInfo, MethodHandle finalizeFn, boolean ownsInitialize) {
        void close() {
            if (ownsInitialize) {
                try {
                    invoke(finalizeFn, MemorySegment.NULL);
                } catch (Exception exception) {
                    logger.debug("PKCS#11 probe: C_Finalize failed: {}", exception.toString());
                }
            }
        }
    }
}
