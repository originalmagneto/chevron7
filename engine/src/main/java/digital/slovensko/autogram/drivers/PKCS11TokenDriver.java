package digital.slovensko.autogram.drivers;

import digital.slovensko.autogram.core.PasswordManager;
import digital.slovensko.autogram.core.SignatureTokenSettings;
import eu.europa.esig.dss.token.AbstractKeyStoreTokenConnection;

import java.nio.file.Path;
import java.util.stream.Stream;

public class PKCS11TokenDriver extends TokenDriver {
    private final PKCS11TokenPresenceProbe.TokenSlot slot;

    public PKCS11TokenDriver(String name, Path path, String shortname, String noKeysHelperText) {
        this(name, path, shortname, noKeysHelperText, null);
    }

    private PKCS11TokenDriver(String name, Path path, String shortname, String noKeysHelperText, PKCS11TokenPresenceProbe.TokenSlot slot) {
        super(name, path, shortname, noKeysHelperText);
        this.slot = slot;
    }

    public Stream<PKCS11TokenDriver> occupiedSlots() {
        return PKCS11TokenPresenceProbe.occupiedSlots(getPath()).stream().map(slot -> {
            var label = slot.label().isEmpty() ? getName() : getName() + " · " + slot.label();
            return new PKCS11TokenDriver(label + " (" + slot.id() + ")", getPath(),
                    getShortname() + "@" + slot.id() + "." + slot.fingerprint(), "", slot);
        });
    }

    public boolean usesProtectedAuthenticationPath() {
        return slot != null && slot.protectedAuthenticationPath();
    }

    public AbstractKeyStoreTokenConnection createToken(PasswordManager pm, SignatureTokenSettings settings) {
        if (slot != null) {
            return new NativePkcs11SignatureToken(getPath().toString(), pm, settings, Long.valueOf(slot.id()));
        }
        var probed = PKCS11TokenPresenceProbe.firstTokenSlotIndex(getPath());
        int slotIndex;
        if (probed.isPresent()) {
            slotIndex = probed.getAsInt();
        } else {
            var configured = settings.getDriverSlotIndex(getShortname());
            slotIndex = configured >= 0 ? configured
                    : "secure_store".equals(getShortname()) ? 1 : -1;
        }
        return new NativePkcs11SignatureToken(getPath().toString(), pm, settings, slotIndex);
    }

    @Override
    public Boolean tokenPresent() {
        if (slot != null) return true;
        return PKCS11TokenPresenceProbe.tokenPresent(getPath()).orElse(null);
    }
}
