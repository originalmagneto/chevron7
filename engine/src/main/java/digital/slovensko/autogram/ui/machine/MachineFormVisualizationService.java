package digital.slovensko.autogram.ui.machine;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import digital.slovensko.autogram.core.SigningParameters;
import digital.slovensko.autogram.core.eforms.EFormUtils;
import digital.slovensko.autogram.core.eforms.FsFormPage;
import eu.europa.esig.dss.enumerations.DigestAlgorithm;
import eu.europa.esig.dss.enumerations.SignatureLevel;
import eu.europa.esig.dss.model.DSSDocument;
import eu.europa.esig.dss.model.InMemoryDocument;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Locale;
import java.util.Optional;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

/// What an electronic form looks like to the person about to sign it: the form's own
/// transformation applied to its data, before any key is asked for.
///
/// The parameters are built through the same `SigningParameters.buildParameters` call a
/// signature of the same request makes, so the transformation shown is the one the
/// signature references (from the request, the container or the form registries), and a
/// form the signature would refuse fails here too. No token, driver or timestamp source is
/// touched.
public final class MachineFormVisualizationService {
    /// A rendered form larger than this is not sent back: the event is one JSON line.
    static final int MAXIMUM_OUTPUT_CHARACTERS = 8 * 1024 * 1024;

    static final int MAXIMUM_OMITTED_VALUES = 20;

    @FunctionalInterface
    interface PageSource {
        Optional<FsFormPage.Page> render(DSSDocument document, String fsFormId, String identifier,
                String schemaIdentifier);
    }

    private final PageSource pages;
    private final long pageTimeoutMillis;

    public MachineFormVisualizationService() {
        this(FsFormPage::render, 15_000);
    }

    MachineFormVisualizationService(PageSource pages, long pageTimeoutMillis) {
        this.pages = pages;
        this.pageTimeoutMillis = pageTimeoutMillis;
    }

    public JsonObject visualize(Path source, EFormRequest eform) throws Exception {
        if (eform == null) {
            throw new MachineProtocolException("PROTOCOL_INVALID_REQUEST");
        }
        var filename = source.getFileName().toString();
        var lower = filename.toLowerCase(Locale.ROOT);
        if (!lower.endsWith(".xml") && !lower.endsWith(".xdcf")) {
            throw new MachineProtocolException("PROTOCOL_INVALID_REQUEST");
        }
        byte[] content;
        try {
            content = Files.readAllBytes(source);
        } catch (IOException exception) {
            throw new MachineProtocolException("VISUALIZATION_READ_FAILED", exception);
        }
        var document = new InMemoryDocument(content, filename, MachineSigningService.detectMimeType(filename, content));
        // The level plays no part in which transformation applies; Baseline B needs no
        // timestamp source.
        var level = SignatureLevel.XAdES_BASELINE_B;
        var parameters = SigningParameters.buildParameters(
                level,
                DigestAlgorithm.SHA256,
                MachineSigningService.containerTypeFor(level),
                MachineSigningService.packagingOf(eform.packaging()),
                false,
                null,
                null,
                null,
                eform.toAttributes(),
                eform.autoLoadEform(),
                eform.fsFormId(),
                false,
                0,
                document,
                null,
                false);

        var payload = new JsonObject();
        var transformation = parameters.getTransformation();
        if (transformation == null) {
            payload.addProperty("kind", "NONE");
            return payload;
        }
        var destination = parameters.getXsltDestinationType();
        var kind = kindOf(destination);
        if (kind == null) {
            payload.addProperty("kind", "UNSUPPORTED");
            payload.addProperty("destinationType", destination == null ? "" : destination);
            return payload;
        }
        var output = EFormUtils.transform(document, transformation);
        if (output.length() > MAXIMUM_OUTPUT_CHARACTERS) {
            throw new MachineProtocolException("VISUALIZATION_TOO_LARGE");
        }
        payload.addProperty("kind", kind);
        payload.addProperty("content", output);
        payload.addProperty("bytes", output.getBytes(StandardCharsets.UTF_8).length);
        if ("TXT".equals(kind)) {
            addPage(payload, page(document, eform.fsFormId(), parameters.getIdentifier(),
                    parameters.getXsdIdentifier()));
        }
        return payload;
    }

    /// The page needs further downloads, so a slow registry costs it, never the text.
    private Optional<FsFormPage.Page> page(DSSDocument document, String fsFormId, String identifier,
            String schemaIdentifier) throws InterruptedException {
        var task = new FutureTask<>(() -> pages.render(document, fsFormId, identifier, schemaIdentifier));
        var thread = new Thread(task, "form-page");
        thread.setDaemon(true);
        thread.start();
        try {
            return task.get(pageTimeoutMillis, TimeUnit.MILLISECONDS);
        } catch (ExecutionException | TimeoutException exception) {
            task.cancel(true);
            return Optional.empty();
        }
    }

    /// The form as its authority draws it, beside the text the signature references.
    private static void addPage(JsonObject payload, Optional<FsFormPage.Page> page) {
        if (page.isEmpty() || page.get().html().length() > MAXIMUM_OUTPUT_CHARACTERS) {
            return;
        }
        payload.addProperty("page", page.get().html());
        var omitted = new JsonArray();
        page.get().omitted().stream().limit(MAXIMUM_OMITTED_VALUES).forEach(omitted::add);
        payload.add("pageOmits", omitted);
        payload.addProperty("pageOmitsCount", page.get().omitted().size());
    }

    /// The destination types upstream Autogram's own visualization shows: HTML and XHTML
    /// as a page, TXT as text.
    static String kindOf(String destinationType) {
        if (destinationType == null) {
            return null;
        }
        return switch (destinationType.trim().toUpperCase(Locale.ROOT)) {
            case "HTML", "XHTML" -> "HTML";
            case "TXT" -> "TXT";
            default -> null;
        };
    }
}
