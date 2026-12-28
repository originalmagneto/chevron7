package digital.slovensko.autogram.core;

import eu.europa.esig.dss.enumerations.DigestAlgorithm;
import eu.europa.esig.dss.enumerations.ImageScaling;
import eu.europa.esig.dss.enumerations.MimeTypeEnum;
import eu.europa.esig.dss.enumerations.SignatureLevel;
import eu.europa.esig.dss.enumerations.VisualSignatureRotation;
import eu.europa.esig.dss.model.InMemoryDocument;
import eu.europa.esig.dss.alert.SilentOnStatusAlert;
import eu.europa.esig.dss.pades.PAdESSignatureParameters;
import eu.europa.esig.dss.pades.SignatureFieldParameters;
import eu.europa.esig.dss.pades.SignatureImageParameters;
import eu.europa.esig.dss.pades.signature.PAdESService;
import eu.europa.esig.dss.spi.validation.CommonCertificateVerifier;
import eu.europa.esig.dss.token.Pkcs12SignatureToken;
import org.apache.pdfbox.Loader;
import org.apache.pdfbox.pdmodel.PDDocument;
import org.apache.pdfbox.pdmodel.PDPage;
import org.apache.pdfbox.pdmodel.common.PDRectangle;
import org.apache.pdfbox.pdmodel.interactive.form.PDSignatureField;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayOutputStream;
import java.security.KeyStore;
import java.util.Objects;

import static org.junit.jupiter.api.Assertions.assertEquals;

/**
 * The app computes the place of the visual signature from what the person sees. This pins how the
 * signing library reads it: from the top left of the media box, before the page rotation and
 * without the crop box. The Swift side is PDFCoordinateConverter.dssField.
 */
class VisibleSignaturePlacementTest {
    @Test
    void theFieldIsMeasuredFromTheUnrotatedMediaBox() throws Exception {
        var keystore = Objects.requireNonNull(
                getClass().getResource("/digital/slovensko/autogram/test.keystore")).getFile();
        var picture = Objects.requireNonNull(
                getClass().getResourceAsStream("/digital/slovensko/autogram/sample.png")).readAllBytes();
        try (var token = new Pkcs12SignatureToken(keystore, new KeyStore.PasswordProtection("".toCharArray()))) {
            var key = token.getKeys().get(0);
            for (int rotation : new int[]{0, 90, 180, 270}) {
                var field = new SignatureFieldParameters();
                field.setPage(1);
                field.setOriginX(340);
                field.setOriginY(562);
                field.setWidth(160);
                field.setHeight(80);
                field.setRotation(VisualSignatureRotation.NONE);
                var image = new SignatureImageParameters();
                image.setImage(new InMemoryDocument(picture, "mark.png", MimeTypeEnum.PNG));
                image.setFieldParameters(field);
                image.setImageScaling(ImageScaling.STRETCH);
                var parameters = new PAdESSignatureParameters();
                parameters.setSignatureLevel(SignatureLevel.PAdES_BASELINE_B);
                parameters.setDigestAlgorithm(DigestAlgorithm.SHA256);
                parameters.setSigningCertificate(key.getCertificate());
                parameters.setGenerateTBSWithoutCertificate(true);
                parameters.setImageParameters(image);

                // The certificate in the test resources expired, only the geometry matters here.
                var verifier = new CommonCertificateVerifier();
                verifier.setAlertOnExpiredCertificate(new SilentOnStatusAlert());
                var service = new PAdESService(verifier);
                var source = new InMemoryDocument(page(rotation), "page.pdf", MimeTypeEnum.PDF);
                var value = token.sign(service.getDataToSign(source, parameters), DigestAlgorithm.SHA256, key);
                try (var stream = service.signDocument(source, parameters, value).openStream();
                     var signed = Loader.loadPDF(stream.readAllBytes())) {
                    var box = ((PDSignatureField) signed.getDocumentCatalog().getAcroForm().getFields().get(0))
                            .getWidgets().get(0).getRectangle();
                    assertEquals(10 + 340, box.getLowerLeftX(), 0.01, "x at " + rotation);
                    assertEquals(20 + 792 - 562 - 80, box.getLowerLeftY(), 0.01, "y at " + rotation);
                    assertEquals(160, box.getWidth(), 0.01);
                    assertEquals(80, box.getHeight(), 0.01);
                }
            }
        }
    }

    private static byte[] page(int rotation) throws Exception {
        try (var document = new PDDocument(); var output = new ByteArrayOutputStream()) {
            var page = new PDPage(new PDRectangle(10, 20, 612, 792));
            page.setCropBox(new PDRectangle(50, 80, 500, 700));
            page.setRotation(rotation);
            document.addPage(page);
            document.save(output);
            return output.toByteArray();
        }
    }
}
