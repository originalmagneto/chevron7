package digital.slovensko.autogram;

import digital.slovensko.autogram.core.SigningParameters;
import digital.slovensko.autogram.core.eforms.EFormUtils;
import digital.slovensko.autogram.core.eforms.dto.EFormAttributes;
import digital.slovensko.autogram.core.eforms.xdc.XDCBuilder;
import eu.europa.esig.dss.enumerations.ASiCContainerType;
import eu.europa.esig.dss.enumerations.DigestAlgorithm;
import eu.europa.esig.dss.enumerations.MimeTypeEnum;
import eu.europa.esig.dss.enumerations.SignatureLevel;
import eu.europa.esig.dss.enumerations.SignaturePackaging;
import eu.europa.esig.dss.model.InMemoryDocument;

import org.junit.jupiter.api.Test;

import javax.xml.crypto.dsig.CanonicalizationMethod;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

import static org.junit.jupiter.api.Assertions.assertEquals;

class XDCBuilderTests {
    @Test
    void testTransformsPlainHtmlWithoutAddingNamespaces() throws IOException {
        var transformation = new String(this.getClass().getResourceAsStream("general_agenda.xslt").readAllBytes(), StandardCharsets.UTF_8);
        var xsdSchema = new String(this.getClass().getResourceAsStream("general_agenda.xsd").readAllBytes(), StandardCharsets.UTF_8);

        var document = new InMemoryDocument(this.getClass().getResourceAsStream("general_agenda.xml").readAllBytes(), "general_agenda.xml", MimeTypeEnum.XML);

        var params = SigningParameters.buildParameters(
            SignatureLevel.XAdES_BASELINE_B,
            DigestAlgorithm.SHA256,
            ASiCContainerType.ASiC_E,
            SignaturePackaging.ENVELOPING,
            false,
            CanonicalizationMethod.INCLUSIVE,
            CanonicalizationMethod.INCLUSIVE,
            CanonicalizationMethod.INCLUSIVE,
            new EFormAttributes(
                    "http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9",
                    transformation,
                    xsdSchema,
                    "http://data.gov.sk/def/container/xmldatacontainer+xml/1.1",
                    null,
                    null,
                    false),
            false,
            null,
            false,
            800,
            document,
            null,
            true);

        var out = XDCBuilder.transform(params, document.getName(), EFormUtils.getXmlFromDocument(document));
        var transformed = new String(out.openStream().readAllBytes(), StandardCharsets.UTF_8);

        var expected = new String(this.getClass().getResourceAsStream("general_agenda_xdc.xml").readAllBytes(), StandardCharsets.UTF_8);

        // couldn't find a way to compare XMLs without the newline at the end
        // delete \n or \r\n from the end of the string
        expected = expected.replaceAll("\\r\\n$|\\n$", "");
        assertEquals(expected, transformed);
    }

    // Upstream autogram ab54f4f9: the same form saved in windows-1250 builds
    // the very same container as its UTF-8 original.
    @Test
    void testWindows1250FormBuildsTheSameContainerAsUtf8() throws IOException {
        var transformation = new String(this.getClass().getResourceAsStream("general_agenda.xslt").readAllBytes(), StandardCharsets.UTF_8);
        var xsdSchema = new String(this.getClass().getResourceAsStream("general_agenda.xsd").readAllBytes(), StandardCharsets.UTF_8);
        var utf8 = new String(this.getClass().getResourceAsStream("general_agenda.xml").readAllBytes(), StandardCharsets.UTF_8);
        var body = utf8.replaceFirst("^\\s*<\\?xml[^>]*\\?>", "");
        var cp1250 = ("<?xml version=\"1.0\" encoding=\"windows-1250\"?>" + body + "<!-- ťažká žaba -->")
                .getBytes(java.nio.charset.Charset.forName("windows-1250"));
        var reference = ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + body + "<!-- ťažká žaba -->")
                .getBytes(StandardCharsets.UTF_8);

        var outputs = new java.util.ArrayList<String>();
        for (var bytes : java.util.List.of(cp1250, reference)) {
            var document = new InMemoryDocument(bytes, "general_agenda.xml", MimeTypeEnum.XML);
            var params = SigningParameters.buildParameters(
                SignatureLevel.XAdES_BASELINE_B,
                DigestAlgorithm.SHA256,
                ASiCContainerType.ASiC_E,
                SignaturePackaging.ENVELOPING,
                false,
                CanonicalizationMethod.INCLUSIVE,
                CanonicalizationMethod.INCLUSIVE,
                CanonicalizationMethod.INCLUSIVE,
                new EFormAttributes(
                        "http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9",
                        transformation,
                        xsdSchema,
                        "http://data.gov.sk/def/container/xmldatacontainer+xml/1.1",
                        null,
                        null,
                        false),
                false,
                null,
                false,
                800,
                document,
                null,
                true);
            var out = XDCBuilder.transform(params, document.getName(), EFormUtils.getXmlFromDocument(document));
            outputs.add(new String(out.openStream().readAllBytes(), StandardCharsets.UTF_8));
        }

        assertEquals(outputs.get(1), outputs.get(0));
        org.junit.jupiter.api.Assertions.assertTrue(body.chars().anyMatch(c -> c > 127), "the fixture must carry diacritics");
    }
}
