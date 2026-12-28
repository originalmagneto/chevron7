package digital.slovensko.autogram.ui.machine;

import digital.slovensko.autogram.core.eforms.FsFormPage;
import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Base64;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/// The transformation comes from the page and runs when the confirmation opens, before
/// anything is signed. Whatever it asks for, it reads no file, reaches no server and
/// calls no Java.
class MachineFormVisualizationServiceTest {
    @TempDir
    Path directory;

    private HttpServer server;
    private final AtomicInteger hits = new AtomicInteger();

    @BeforeEach
    void startServer() throws Exception {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> {
            hits.incrementAndGet();
            var body = "<a>reached</a>".getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(200, body.length);
            try (var output = exchange.getResponseBody()) {
                output.write(body);
            }
        });
        server.start();
    }

    @AfterEach
    void stopServer() {
        server.stop(0);
    }

    @Test
    void aStylesheetFromThePageReadsNoFileReachesNoServerAndCallsNoJava() throws Exception {
        var secret = Files.writeString(directory.resolve("secret.txt"), "TAJNE-123");
        var url = "http://127.0.0.1:" + server.getAddress().getPort() + "/ping";
        var refused = new String[] {
                "<xsl:value-of select=\"unparsed-text('" + secret.toUri() + "')\"/>",
                "<xsl:copy-of select=\"document('" + secret.toUri() + "')\"/>",
                "<xsl:copy-of select=\"document('" + url + "')\"/>",
                "<xsl:value-of select=\"unparsed-text('" + url + "')\"/>",
                "<xsl:value-of select=\"Q{java:java.lang.System}getProperty('user.home')\"/>"
        };
        for (var body : refused) {
            var outcome = render(body);
            assertFalse(outcome.contains("TAJNE-123"), body);
            assertFalse(outcome.contains("reached"), body);
            assertFalse(outcome.contains(System.getProperty("user.home")), body);
        }
        var imported = "<?xml version=\"1.0\"?><xsl:stylesheet version=\"1.0\" xmlns:xsl=\"http://www.w3.org/1999/XSL/Transform\">"
                + "<xsl:import href=\"" + url + "\"/><xsl:template match=\"/\"><p/></xsl:template></xsl:stylesheet>";
        render(imported.getBytes(StandardCharsets.UTF_8));
        assertEquals(0, hits.get());
        assertFalse(render("<xsl:value-of select=\"environment-variable('HOME')\"/>").contains(System.getenv("HOME")));
        assertTrue(render("<p>ok</p>").contains("<p>ok</p>"));
        // The server itself answers, so a zero above means the stylesheet never reached it.
        try (var stream = java.net.URI.create(url).toURL().openStream()) {
            stream.readAllBytes();
        }
        assertEquals(1, hits.get());
    }

    /// The text is what the signature references; the page is extra and may never cost it.
    @Test
    void aTextFormAlsoCarriesItsPageWhenThereIsOne() throws Exception {
        var source = Files.write(directory.resolve("form.xml"), resource("general_agenda.xml"));
        var text = new String(stylesheet("Text"), StandardCharsets.UTF_8).replace("method=\"html\"", "method=\"text\"")
                .getBytes(StandardCharsets.UTF_8);
        var shown = new MachineFormVisualizationService((document, form, identifier, schema) -> Optional.of(
                new FsFormPage.Page("<p>page</p>", List.of("Rok: 2026"))),
                5_000).visualize(source, eform(text));
        assertEquals("TXT", shown.get("kind").getAsString());
        assertEquals("Text", shown.get("content").getAsString());
        assertEquals("<p>page</p>", shown.get("page").getAsString());
        assertEquals("[\"Rok: 2026\"]", shown.get("pageOmits").toString());

        for (MachineFormVisualizationService.PageSource failing : List.<MachineFormVisualizationService.PageSource>of(
                (document, form, identifier, schema) -> Optional.empty(),
                (document, form, identifier, schema) -> { throw new IllegalStateException(); },
                (document, form, identifier, schema) -> {
                    java.util.concurrent.locks.LockSupport.parkNanos(5_000_000_000L);
                    return Optional.empty();
                })) {
            var plain = new MachineFormVisualizationService(failing, 100).visualize(source, eform(text));
            assertEquals("Text", plain.get("content").getAsString());
            assertFalse(plain.has("page"));
        }
    }

    @Test
    void refusesAnythingButFormXml() throws Exception {
        var pdf = Files.writeString(directory.resolve("form.pdf"), "%PDF-1.7\n%%EOF");
        var exception = assertThrows(MachineProtocolException.class, () -> new MachineFormVisualizationService()
                .visualize(pdf, eform(stylesheet("<p/>"))));
        assertEquals("PROTOCOL_INVALID_REQUEST", exception.getMessage());
    }

    @Test
    void namesTheKindsTheConfirmationCanShow() {
        assertEquals("HTML", MachineFormVisualizationService.kindOf("HTML"));
        assertEquals("HTML", MachineFormVisualizationService.kindOf(" xhtml "));
        assertEquals("TXT", MachineFormVisualizationService.kindOf("TXT"));
        assertEquals(null, MachineFormVisualizationService.kindOf("FO"));
        assertEquals(null, MachineFormVisualizationService.kindOf(null));
    }

    /// The rendered page, or the failure's text when the transformation was refused.
    private String render(String body) throws Exception {
        return render(stylesheet(body));
    }

    private String render(byte[] stylesheet) throws Exception {
        var source = directory.resolve("form.xml");
        Files.write(source, resource("general_agenda.xml"));
        try {
            var payload = new MachineFormVisualizationService().visualize(source, eform(stylesheet));
            return payload.has("content") ? payload.get("content").getAsString() : payload.toString();
        } catch (Exception exception) {
            return String.valueOf(exception);
        }
    }

    private static byte[] stylesheet(String body) {
        return ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><xsl:stylesheet version=\"3.0\""
                + " xmlns:xsl=\"http://www.w3.org/1999/XSL/Transform\"><xsl:output method=\"html\"/>"
                + "<xsl:template match=\"/\"><html><body>" + body + "</body></html></xsl:template></xsl:stylesheet>")
                .getBytes(StandardCharsets.UTF_8);
    }

    private static EFormRequest eform(byte[] transformation) throws Exception {
        var encoder = Base64.getEncoder();
        return new EFormRequest("http://data.gov.sk/def/container/xmldatacontainer+xml/1.1",
                encoder.encodeToString(resource("general_agenda.xsd")), encoder.encodeToString(transformation),
                "http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9", null, null, null, null, null,
                false, false, null, null);
    }

    private static byte[] resource(String name) throws Exception {
        try (var stream = MachineFormVisualizationServiceTest.class
                .getResourceAsStream("/digital/slovensko/autogram/" + name)) {
            return stream.readAllBytes();
        }
    }
}
