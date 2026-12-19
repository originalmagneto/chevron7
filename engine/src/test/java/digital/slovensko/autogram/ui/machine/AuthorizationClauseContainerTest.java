package digital.slovensko.autogram.ui.machine;

import digital.slovensko.autogram.core.SigningKey;
import eu.europa.esig.dss.enumerations.SignatureLevel;
import eu.europa.esig.dss.model.InMemoryDocument;
import eu.europa.esig.dss.spi.validation.CommonCertificateVerifier;
import eu.europa.esig.dss.validation.SignedDocumentValidator;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/// The SAK authorization (uznesenie P SAK č. 20/6/2026, čl. 8 písm. b), čl. 10 ods. 2): the
/// client's signed ASiC-E gets the register's clause as a further data object, repacked with
/// every existing entry unchanged, and the advocate's signature over the existing container
/// must then cover the document and the clause, at Baseline T, leaving the client's
/// signature byte for byte as it was.
class AuthorizationClauseContainerTest {
    private static final String TSA = "http://tsa.example.test/qts";

    @Test
    void theAdvocatesSignatureCoversTheDocumentAndTheAddedClause() throws Exception {
        var clientContainer = TestContainers.signedXadesContainer(
                Map.of("Zmluva o prevode.pdf", TestContainers.resource("sample.pdf")));
        var repacked = withAddedEntry(clientContainer, "Doložka autorizácie.pdf",
                "%PDF-1.7 doložka SAK".getBytes(StandardCharsets.UTF_8), null);

        assertAuthorized(repacked, signExistingContainer(repacked));
    }

    /// The container the app writes (`AuthorizationContainer.adding` in the Swift client): entries
    /// sorted and stored, the clause's name flagged UTF-8. Made once from a container that
    /// `TestContainers` signed and the sample PDF, so it holds nothing private.
    @Test
    void theContainerTheAppRepacksIsSignedTheSameWay() throws Exception {
        var repacked = TestContainers.resource("authorization-swift-repacked.asice");

        assertAuthorized(repacked, signExistingContainer(repacked));
    }

    /// Some writers name the only signature `META-INF/signatures.xml`; the advocate's must
    /// still be a new entry beside it.
    @Test
    void aClientSignatureNamedSignaturesXmlStaysAsItWas() throws Exception {
        var clientContainer = TestContainers.signedXadesContainer(
                Map.of("Zmluva o prevode.pdf", TestContainers.resource("sample.pdf")));
        var repacked = withAddedEntry(clientContainer, "Doložka autorizácie.pdf",
                "%PDF-1.7 doložka SAK".getBytes(StandardCharsets.UTF_8), "META-INF/signatures.xml");
        assertTrue(entries(repacked).containsKey("META-INF/signatures.xml"));

        assertAuthorized(repacked, signExistingContainer(repacked));
    }

    /// Every entry but the manifest keeps its bytes, exactly one signature is new, it covers
    /// every document, carries a signature timestamp, and DSS finds all signatures intact.
    private static void assertAuthorized(byte[] repacked, byte[] signed) throws Exception {
        var before = entries(repacked);
        var after = entries(signed);
        for (var entry : before.entrySet()) {
            if (!entry.getKey().equals("META-INF/manifest.xml")) {
                assertArrayEquals(entry.getValue(), after.get(entry.getKey()), entry.getKey());
            }
        }
        var newSignatures = after.keySet().stream()
                .filter(name -> name.startsWith("META-INF/") && name.contains("signatures") && !before.containsKey(name))
                .toList();
        assertEquals(1, newSignatures.size(), after.keySet().toString());
        var advocate = new String(after.get(newSignatures.getFirst()), StandardCharsets.UTF_8);
        for (var name : before.keySet()) {
            if (!name.equals("mimetype") && !name.startsWith("META-INF/")) {
                assertTrue(references(advocate, name), name + " is not covered: " + advocate);
            }
        }
        assertTrue(advocate.contains("SignatureTimeStamp"), "the advocate's signature carries no signature timestamp");

        var validator = SignedDocumentValidator.fromDocument(new InMemoryDocument(signed, "autorizacia.asice"));
        validator.setCertificateVerifier(new CommonCertificateVerifier());
        var diagnostic = validator.validateDocument().getDiagnosticData();
        assertEquals(before.keySet().stream().filter(name -> name.startsWith("META-INF/") && name.contains("signatures")).count() + 1,
                diagnostic.getSignatures().size());
        for (var signature : diagnostic.getSignatures()) {
            assertTrue(signature.isSignatureIntact(), signature.getId());
            assertTrue(signature.isSignatureValid(), signature.getId());
        }
        // The level the app reports, as for every other signature it inspects.
        var path = java.nio.file.Files.createTempFile("autorizacia", ".asice");
        try {
            java.nio.file.Files.write(path, signed);
            var formats = new MachineInspectionService().inspect(path).getAsJsonArray("signatures").asList().stream()
                    .map(signature -> signature.getAsJsonObject().get("format").getAsString()).toList();
            assertTrue(formats.contains("XAdES_BASELINE_T"), formats.toString());
        } finally {
            java.nio.file.Files.deleteIfExists(path);
        }
    }

    // Helpers

    private static byte[] signExistingContainer(byte[] container) throws Exception {
        var settings = new MachineSettings(true);
        settings.setSignatureLevel(SignatureLevel.XAdES_BASELINE_T);
        settings.answerTimestampsWith(ContentTimestampTest.authority());
        settings.setTsaServer(TSA, new eu.europa.esig.dss.service.http.commons.TimestampDataLoader());
        var retained = new MachineSigningFileSystem.RetainedFile() {
            private byte[] content = new byte[0];

            @Override
            public byte[] readAll() {
                return content;
            }

            @Override
            public void replaceContent(byte[] replacement) {
                content = replacement.clone();
            }

            @Override
            public void close() {
            }
        };
        var responder = new MachineFileResponder(retained, () -> { });
        var job = MachineSigningService.DefaultSigningSession.signingJob(container, "/tmp/autorizacia.asice", responder,
                settings, null, List.of());
        // A certificate valid now: DSS names an expired signer's timestamped signature Baseline B.
        try (var token = ContentTimestampTest.caIssuedToken()) {
            job.signWithKeyAndRespond(new SigningKey(token, token.getKeys().get(0)));
        }
        return retained.readAll();
    }

    /// The repack the app does: every entry with its bytes, `mimetype` first and stored, the
    /// clause added and named in the manifest.
    static byte[] withAddedEntry(byte[] container, String name, byte[] content, String signatureName) throws Exception {
        var existing = entries(container);
        var output = new ByteArrayOutputStream();
        try (var zip = new ZipOutputStream(output)) {
            for (var entry : existing.entrySet()) {
                var bytes = entry.getValue();
                if (entry.getKey().equals("META-INF/manifest.xml")) {
                    var manifest = new String(bytes, StandardCharsets.UTF_8).replace("</manifest:manifest>",
                            "<manifest:file-entry manifest:full-path=\"" + name
                                    + "\" manifest:media-type=\"application/pdf\"/></manifest:manifest>");
                    bytes = manifest.getBytes(StandardCharsets.UTF_8);
                }
                var entryName = signatureName != null && entry.getKey().startsWith("META-INF/signatures")
                        ? signatureName : entry.getKey();
                put(zip, entryName, bytes, entry.getKey().equals("mimetype"));
            }
            put(zip, name, content, false);
        }
        return output.toByteArray();
    }

    private static void put(ZipOutputStream zip, String name, byte[] bytes, boolean stored) throws Exception {
        var entry = new ZipEntry(name);
        if (stored) {
            var crc = new CRC32();
            crc.update(bytes);
            entry.setMethod(ZipEntry.STORED);
            entry.setSize(bytes.length);
            entry.setCompressedSize(bytes.length);
            entry.setCrc(crc.getValue());
        }
        zip.putNextEntry(entry);
        zip.write(bytes);
        zip.closeEntry();
    }

    private static Map<String, byte[]> entries(byte[] container) throws Exception {
        var entries = new LinkedHashMap<String, byte[]>();
        try (var zip = new ZipInputStream(new ByteArrayInputStream(container))) {
            for (var entry = zip.getNextEntry(); entry != null; entry = zip.getNextEntry()) {
                entries.put(entry.getName(), zip.readAllBytes());
            }
        }
        return entries;
    }

    /// DSS percent-encodes a space but keeps diacritics, so the references are compared decoded.
    private static boolean references(String signatureXml, String fileName) {
        var matcher = java.util.regex.Pattern.compile("<ds:Reference [^>]*URI=\"([^\"#][^\"]*)\"").matcher(signatureXml);
        while (matcher.find()) {
            if (java.net.URLDecoder.decode(matcher.group(1).replace("+", "%2B"), StandardCharsets.UTF_8).equals(fileName)) {
                return true;
            }
        }
        return false;
    }
}
