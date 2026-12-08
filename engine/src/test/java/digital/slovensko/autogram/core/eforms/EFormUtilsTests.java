package digital.slovensko.autogram.core.eforms;

import digital.slovensko.autogram.core.eforms.xdc.XDCValidator;
import digital.slovensko.autogram.core.errors.XMLValidationException;
import digital.slovensko.autogram.util.XMLUtils;
import eu.europa.esig.dss.model.InMemoryDocument;
import org.junit.jupiter.api.Assertions;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

import java.io.ByteArrayInputStream;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;


public class EFormUtilsTests {
    @ParameterizedTest
    @CsvSource({
            "dic_fs792_772_exte.xml,792_772",
            "dic_fs792_772_.xml,792_772",
            "dic_fs792_772.xml,792_772",
            "dic_fs792_772exte.xml,792_772",
            "dic2120515056_fs792_772_indented.xml,792_772",
            "dic2120515056_fs792_772indented.xml,792_772",
            "dic2120515056_fs792_772.xml,792_772",
            "dic_fs2682_712__idk.xml,2682_712",
            "dic_fs2682_712idk.xml,2682_712",
            "dic_fs2682_712_idk.xml,2682_712",
            "dic2120515056_fs792_772__1__0.xml,792_772",
            "invalid.xml,"
    })
    void testGetFsFormIdFromFilename(String filename, String expected) {
        Assertions.assertEquals(expected, EFormUtils.getFsFormIdFromFilename(filename));
    }

    @ParameterizedTest
    @CsvSource({
            "792_772,792_772"
    })
    void testTranslateFsFormId(String fsFormId, String expected) {
        Assertions.assertEquals(expected, EFormUtils.translateFsFormId(fsFormId));
    }

    @ParameterizedTest
    @CsvSource({
            "http://www.justice.gov.sk/Forms,true",
            "http://www.justice.gov.sk/Forms http://eformulare.justice.sk/path/form.xsd,true",
            "http://eformulare.justice.sk/form,true",
            "https://eformulare.justice.sk/form,true",
            "http://evil.com/form http://www.justice.gov.sk/form.xsd,false",
            "http://evil.com/?x=justice.gov.sk/Forms,false",
            "http://httpbin.org/forms,false",
    })
    void testIsOrsrUri(String uri, boolean expected) {
        Assertions.assertEquals(expected, EFormUtils.isOrsrUri(uri));
    }

    @Test
    void testIsOrsrUriReturnsFalseForNull() {
        Assertions.assertFalse(EFormUtils.isOrsrUri(null));
    }

    private static final String KV_DPH_NS = "https://ekr.financnasprava.sk/Formulare/XSD/kv_dph_2025.xsd";

    private static String kvDph(String encoding) {
        return "<?xml version=\"1.0\" encoding=\"" + encoding + "\"?>\n"
                + "<KVDPH_2025 xmlns=\"" + KV_DPH_NS + "\">\n"
                + "    <Identifikacia><Ulica>Bratislavská ťava</Ulica></Identifikacia>\n"
                + "</KVDPH_2025>\n";
    }

    private static String street(org.w3c.dom.Document parsed) {
        return parsed.getElementsByTagNameNS(KV_DPH_NS, "Ulica").item(0).getTextContent();
    }

    // Upstream autogram ab54f4f9: a windows-1250 form file used to fail.
    @Test
    void testGetXmlFromDocumentHonorsWindows1250Declaration() {
        var content = kvDph("windows-1250").getBytes(Charset.forName("windows-1250"));
        var parsed = EFormUtils.getXmlFromDocument(new InMemoryDocument(content, "kv-dph.xml"));
        Assertions.assertEquals("Bratislavská ťava", street(parsed));
    }

    // A web form's XML arrives as UTF-8 text and may keep a stale declaration;
    // valid UTF-8 is read as UTF-8, as before.
    @Test
    void testGetXmlFromDocumentReadsValidUtf8AsUtf8DespiteStaleDeclaration() {
        var content = kvDph("windows-1250").getBytes(StandardCharsets.UTF_8);
        var parsed = EFormUtils.getXmlFromDocument(new InMemoryDocument(content, "kv-dph.xml"));
        Assertions.assertEquals("Bratislavská ťava", street(parsed));
    }

    @Test
    void testGetXmlFromDocumentReadsUtf8() {
        var content = kvDph("UTF-8").getBytes(StandardCharsets.UTF_8);
        var parsed = EFormUtils.getXmlFromDocument(new InMemoryDocument(content, "kv-dph.xml"));
        Assertions.assertEquals("Bratislavská ťava", street(parsed));
    }

    private static String xdc(String encoding, String beforeForm, String identifierAttribute, String formAttributes) {
        return "<?xml version=\"1.0\" encoding=\"" + encoding + "\"?>"
                + "<XMLDataContainer xmlns=\"" + EFormUtils.XDC_XMLNS + "\">"
                + "<XMLData ContentType=\"application/xml; charset=UTF-8\"" + identifierAttribute + " Version=\"1.0\">"
                + beforeForm
                + "<Form xmlns=\"urn:test\"" + formAttributes + "><Text>Žilina</Text></Form>"
                + "</XMLData>"
                + "<UsedSchemasReferenced>"
                + "<UsedXSDReference TransformAlgorithm=\"http://www.w3.org/2006/12/xml-c14n11\" DigestMethod=\"urn:oid:2.16.840.1.101.3.4.2.1\" DigestValue=\"AA==\">https://example.test/form.xsd</UsedXSDReference>"
                + "<UsedPresentationSchemaReference TransformAlgorithm=\"http://www.w3.org/2006/12/xml-c14n11\" DigestMethod=\"urn:oid:2.16.840.1.101.3.4.2.1\" DigestValue=\"AA==\" ContentType=\"application/xslt+xml\" MediaDestinationTypeDescription=\"HTML\" Language=\"sk\">https://example.test/form.xslt</UsedPresentationSchemaReference>"
                + "</UsedSchemasReferenced>"
                + "</XMLDataContainer>";
    }

    private static org.w3c.dom.Element xdcElement(String xml) throws Exception {
        return XMLUtils.getSecureDocumentBuilder()
                .parse(new ByteArrayInputStream(xml.getBytes(StandardCharsets.UTF_8))).getDocumentElement();
    }

    @Test
    void testIsXdcContentAcceptsWindows1250Container() {
        var content = xdc("windows-1250", "", " Identifier=\"urn:test/1.0\"", "").getBytes(Charset.forName("windows-1250"));
        Assertions.assertTrue(XDCValidator.isXDCContent(new InMemoryDocument(content, "form.xdcf")));
    }

    // Upstream autogram 4875a6d0: the schemaLocation names the form without /form.xsd.
    @Test
    void testGetFormUriFallsBackToSchemaLocationWithoutFormXsd() throws Exception {
        var element = xdcElement(xdc("UTF-8", "", "",
                " xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:schemaLocation=\"http://schemas.gov.sk/form/App.Test/1.0/form.xsd\""));
        Assertions.assertEquals("http://schemas.gov.sk/form/App.Test/1.0", EFormUtils.getFormUri(element));
    }

    @Test
    void testGetFormUriTreatsEmptyIdentifierAsNone() throws Exception {
        var element = xdcElement(xdc("UTF-8", "", " Identifier=\"\"", ""));
        Assertions.assertNull(EFormUtils.getFormUri(element));
    }

    @Test
    void testFormAfterCommentInXmlDataIsFound() throws Exception {
        var xml = xdc("UTF-8", "\n  <!-- vyplnené portálom --><?pi data?>\n  ", "", "");
        var form = EFormUtils.getEformXmlFromXdcDocument(new InMemoryDocument(xml.getBytes(StandardCharsets.UTF_8), "form.xdcf"));
        Assertions.assertEquals("Form", form.getDocumentElement().getLocalName());
    }

    // XMLData is mixed content in the container schema, so text before the
    // form would be signed without being validated or shown: still refused.
    @Test
    void testTextBeforeFormInXmlDataIsStillRefused() {
        var xml = xdc("UTF-8", "neviditeľný text", "", "");
        var document = new InMemoryDocument(xml.getBytes(StandardCharsets.UTF_8), "form.xdcf");
        Assertions.assertThrows(XMLValidationException.class, () -> EFormUtils.getEformXmlFromXdcDocument(document));
    }
}
