package digital.slovensko.autogram.core.eforms;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

import eu.europa.esig.dss.enumerations.MimeTypeEnum;
import eu.europa.esig.dss.model.DSSDocument;
import eu.europa.esig.dss.model.InMemoryDocument;
import eu.europa.esig.dss.service.http.commons.FileCacheDataLoader;

/// The page the financial administration draws for a tax form, read before signing. Everything
/// here is a made-up form in a made-up registry.
class FsFormPageTest {
    private static final String BASE = FsEFormResources.SOURCE_URL + "TESTv25/1.0/";
    private static final String FORMS = "<f:forms xmlns:f=\"urn:meta.slovensko.digital:1.0\">"
            + "<f:form sdIdentifier=\"792_1\" slug=\"TESTv25\" version=\"1.0\" xdcIdentifier=\"http://data.gov.sk/doc/eform/TEST/1.0\"/></f:forms>";
    private static final String MANIFEST = "<m:Manifest xmlns:m=\"urn:manifest:1.0\">"
            + "<m:file-entry m:media-destination=\"sign\" m:media-language=\"sk\" m:full-path=\"Content\\form.sb.xslt\"/>"
            + "<m:file-entry m:media-destination=\"x-xslt-ro\" m:media-language=\"sk\" m:full-path=\"Content\\form.ro.xslt\"/></m:Manifest>";
    private static final String LAYOUT = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE xsl:stylesheet [ <!ENTITY nbsp "&#160;"> ]>
            <xsl:stylesheet version="2.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
            <xsl:output method="xml" doctype-system="http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd"
                doctype-public="-//W3C//DTD XHTML 1.0 Strict//EN"/>
            <xsl:template match="/"><xsl:text disable-output-escaping="yes">&lt;!DOCTYPE html&gt;</xsl:text><html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title>
            <link href="Styles/base.css" rel="stylesheet"/><link href="https://example.com/x.css" rel="stylesheet"/>
            <script src="Scripts/a.js"></script>
            <script><xsl:text disable-output-escaping="yes">if (a &amp;&amp; b) run();</xsl:text></script></head>
            <body onload="run()"><noscript><p>Povoľte JavaScript</p></noscript><h1>Výkaz&nbsp;DPH</h1><div class="clear"/>
            <xsl:text disable-output-escaping="yes">Základ dane&lt;br /&gt;&lt;b&gt;v eurách&lt;/b&gt;</xsl:text>
            <input type="text" disabled="disabled" value="{//Nazov}"/>
            <select disabled="disabled"><option value="">-</option>
            <option value="2025"><xsl:if test="//Rok = '2025'"><xsl:attribute name="selected">selected</xsl:attribute></xsl:if>2025</option></select>
            <input type="radio"><xsl:attribute name="value">riadny</xsl:attribute><xsl:if test="//Druh = 'R'"><xsl:attribute name="checked">checked</xsl:attribute></xsl:if></input>
            <span><xsl:value-of select="//Den"/></span>
            <input type="button" value="Zrušiť"/></body></html></xsl:template></xsl:stylesheet>
            """;

    @Test
    void drawsTheFormWithNothingToRunOrLoad() {
        var html = page(form("2025"), registry(LAYOUT)).orElseThrow().html();
        assertTrue(html.startsWith("<!DOCTYPE html>"), html);
        assertTrue(html.contains("value=\"Vzorová firma\""), html);
        assertTrue(html.contains(".clear{clear:both"), html);
        assertTrue(html.contains("Základ dane<br><b>v eurách</b>"), html);
        // An empty div closed as XML would swallow the rest of the page.
        assertTrue(html.contains("<div class=\"clear\"></div>"), html);
        for (var unwanted : List.of("<script", "<link", "noscript", "example.com", "Zrušiť", "url(", "@import")) {
            assertFalse(html.contains(unwanted), unwanted + " in " + html);
        }
    }

    /// The 2025 layouts offer 2025 as the only year; a 2026 statement must not hide its year.
    @Test
    void namesWhatThePageDoesNotShow() {
        assertEquals(List.of("Rok: 2026"), page(form("2026"), registry(LAYOUT)).orElseThrow().omitted());
        assertEquals(List.of(), page(form("2025"), registry(LAYOUT)).orElseThrow().omitted());
    }

    /// Markup inside the person's own data stays the text it is.
    @Test
    void dataNeverBecomesMarkup() {
        var xml = "<Vykaz><Nazov>a</Nazov><Den>&lt;b&gt;tučné&lt;/b&gt;</Den></Vykaz>";
        var html = page(new InMemoryDocument(xml.getBytes(StandardCharsets.UTF_8), "form.xml", MimeTypeEnum.XML),
                registry(LAYOUT)).orElseThrow().html();
        assertTrue(html.contains("&lt;b&gt;tučné&lt;/b&gt;"), html);
    }

    @Test
    void aFormWithoutALayoutHasNoPage() {
        var registry = registry(LAYOUT);
        registry.put(BASE + "META-INF/manifest.xml", MANIFEST.replace("x-xslt-ro", "x-other"));
        assertTrue(page(form("2025"), registry).isEmpty());
        registry = registry(LAYOUT);
        registry.put(BASE + "META-INF/manifest.xml", MANIFEST.replace("form.ro.xslt", "..\\..\\form.ro.xslt"));
        assertTrue(page(form("2025"), registry).isEmpty());
        assertTrue(page(form("2025"), new HashMap<>()).isEmpty());
    }

    /// The tax portal names no form id. Its identifier is the slug, its schema address differs
    /// from the registry's in the case of one folder (DPHv25 as the portal sends it).
    @Test
    void findsTheFormByWhatThePortalSends() {
        var identifier = "https://ekr.financnasprava.sk/xdc/TESTv25/1.0";
        assertTrue(page(identifier, null, registry(LAYOUT)).isPresent());

        var registry = registry(LAYOUT);
        registry.put(FsEFormResources.SOURCE_URL + "forms.xml", FORMS.replace(
                "http://data.gov.sk/doc/eform/TEST/1.0", "https://ekr.financnasprava.sk/Formulare/xsd/test2025.xsd"));
        var schema = "https://ekr.financnasprava.sk/Formulare/XSD/test2025.xsd";
        assertTrue(page("https://ekr.financnasprava.sk/other", schema, registry).isPresent());
        assertTrue(page(null, schema, registry).isPresent());
        assertTrue(page(null, schema.replace("test", "none"), registry).isEmpty());
        assertTrue(page("https://ekr.financnasprava.sk/xdc/../x/1.0", null, registry).isEmpty());
    }

    /// Nothing about another authority's form is asked of the tax registry.
    @Test
    void looksUpNoOtherAuthoritysForm() {
        var asked = new java.util.concurrent.atomic.AtomicInteger();
        var loader = new EFormResourceLoader(new FileCacheDataLoader() {
            @Override
            public DSSDocument getDocument(String url) {
                asked.incrementAndGet();
                return null;
            }
        });
        for (var identifier : new String[] { null, "", "http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9",
                "https://example.com/ekr.financnasprava.sk/xdc/TESTv25/1.0" }) {
            assertTrue(FsFormPage.render(form("2025"), null, identifier, identifier, loader).isEmpty());
        }
        assertEquals(0, asked.get());
    }

    private static Optional<FsFormPage.Page> page(String identifier, String schema, Map<String, String> registry) {
        return FsFormPage.render(form("2025"), null, identifier, schema,
                new EFormResourceLoader(new RegistryLoader(registry)));
    }

    /// Any other declaration stays and the secure parser refuses it.
    @Test
    void onlyTheKnownEntityDeclarationIsReplaced() {
        var hostile = LAYOUT.replace("<!ENTITY nbsp \"&#160;\">", "<!ENTITY nbsp SYSTEM \"file:///etc/hosts\">");
        assertEquals(hostile, FsFormPage.withoutDoctype(hostile));
        assertTrue(page(form("2025"), registry(hostile)).isEmpty());
    }

    /// The registry's real layouts, kept out of the repository: CHEVRON7_FS_FORMS names a folder.
    @ParameterizedTest
    @CsvSource({ "KVDPHv25,607,kv.xml", "DPHv25,616,dph.xml" })
    @EnabledIfEnvironmentVariable(named = "CHEVRON7_FS_FORMS", matches = ".+")
    void drawsTheRealForms(String slug, String number, String sample) throws Exception {
        var folder = Path.of(System.getenv("CHEVRON7_FS_FORMS"));
        var registry = new HashMap<String, String>();
        var base = FsEFormResources.SOURCE_URL + slug + "/1.0/";
        var layout = "form." + number + ".ro.xslt";
        registry.put(base + "META-INF/manifest.xml", Files.readString(folder.resolve(slug + ".manifest.xml")));
        registry.put(base + "Content/" + layout, Files.readString(folder.resolve(slug + "." + layout)));
        try (var styles = Files.list(folder.resolve("Styles"))) {
            for (var style : styles.toList()) {
                registry.put(base + "Content/Styles/" + style.getFileName(), Files.readString(style));
            }
        }
        var document = new InMemoryDocument(Files.readAllBytes(folder.resolve(sample)), sample, MimeTypeEnum.XML);
        var page = FsFormPage.render(document, null, "https://ekr.financnasprava.sk/xdc/" + slug + "/1.0", null,
                new EFormResourceLoader(new RegistryLoader(registry))).orElseThrow();
        Files.writeString(folder.resolve(slug + ".engine.html"), page.html());
        System.out.println("OMITTED " + slug + " " + page.omitted());
    }

    private static Optional<FsFormPage.Page> page(DSSDocument document, Map<String, String> registry) {
        return FsFormPage.render(document, "792_1", null, null, new EFormResourceLoader(new RegistryLoader(registry)));
    }

    private static DSSDocument form(String year) {
        var xml = "<Vykaz><Nazov>Vzorová firma</Nazov><Rok>" + year + "</Rok><Druh>R</Druh><Opravny>0</Opravny>"
                + "<Den>30.11.2026</Den></Vykaz>";
        return new InMemoryDocument(xml.getBytes(StandardCharsets.UTF_8), "form.xml", MimeTypeEnum.XML);
    }

    private static Map<String, String> registry(String layout) {
        var registry = new HashMap<String, String>();
        registry.put(FsEFormResources.SOURCE_URL + "forms.xml", FORMS);
        registry.put(BASE + "META-INF/manifest.xml", MANIFEST);
        registry.put(BASE + "Content/form.ro.xslt", layout);
        registry.put(BASE + "Content/Styles/base.css",
                "@import 'x.css';.clear{clear:both;background:url(https://example.com/a.png)}");
        return registry;
    }

    private static final class RegistryLoader extends FileCacheDataLoader {
        private final Map<String, String> contents;

        private RegistryLoader(Map<String, String> contents) {
            this.contents = contents;
        }

        @Override
        public DSSDocument getDocument(String url) {
            var content = contents.get(url);
            return content == null ? null : new InMemoryDocument(content.getBytes(StandardCharsets.UTF_8), "resource");
        }
    }
}
